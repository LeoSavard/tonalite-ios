// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo's edit history as a tree, with Tonalité's rules (tonality-editor, crates/xmp/src/history.rs; DESIGN.md §4,
// "Edit history"): the root is the original; every save or checkpoint is a node under the one it was edited from, so
// editing from an older version starts a branch instead of discarding what came after it. A checkpoint taken while the
// same step is still going on folds into it, so a minute of dragging one slider is one step, not forty; a step lasts
// three minutes at most, so an afternoon's editing still leaves a trail.
//
// Unlike Tonalité's, which lives in an XMP sidecar and stores differences, a node here holds its whole recipe: a recipe
// is a few hundred bytes, and the history stays in the app (EditStore), never in the photo.
//
// The same tree keeps a timeline's versions (the owner, 2026-12-16: "We already have a good and light history tool,
// reuse as much of that for the video editor side"): `VersionTree` is the tree over any document that says what
// changed between two of its states (`HistoryDocument`); `History` is it over a photo's recipe, as before, its files
// unchanged.

import ColorScience
import Develop
import Foundation

/// What a history can keep: a document, its blank state (the original's), and the settings that differ between two
/// of its states, by which a step that goes on adjusting what it adjusted folds into one.
public protocol HistoryDocument: Codable, Sendable, Equatable {
    static var blank: Self { get }
    static func changed(from a: Self, to b: Self) -> Set<String>
}

extension EditRecipe: HistoryDocument {
    public static var blank: EditRecipe { EditRecipe() }
    public static func changed(from a: EditRecipe, to b: EditRecipe) -> Set<String> { Setting.changed(from: a, to: b) }
}

/// A photo's edit history.
public typealias History = VersionTree<EditRecipe>

public struct VersionTree<Document: HistoryDocument>: Codable, Sendable, Equatable {
    public static var original: String { "original" }
    /// Past this many nodes, the least interesting are squashed into their children.
    public static var maxNodes: Int { 300 }
    /// How long one checkpoint keeps absorbing later checkpoints of the same session.
    public static var amendWindow: TimeInterval { 180 }

    public enum Kind: String, Codable, Sendable {
        /// The untouched original.
        case original
        /// The edit Photos already held when the history began.
        case imported
        /// A save the person asked for, or the app leaving the screen.
        case save
        /// A checkpoint after a pause in editing; folds later checkpoints in until sealed.
        case auto
    }

    public struct Node: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var parent: String?
        /// The document as it is at this version (a photo's recipe, a timeline).
        public var recipe: Document
        /// When the step began: folding a checkpoint in doesn't move it.
        public var created: Date
        /// When it last changed.
        public var updated: Date
        public var kind: Kind
        public var label: String?
        /// The editing session (one opening of the photo) that made it, so only its own checkpoints fold together.
        public var session: String?
        /// Saved to Photos from this version: it is never rewritten or squashed.
        public var exported = false

        public init(
            id: String, parent: String?, recipe: Document, created: Date, updated: Date, kind: Kind,
            label: String? = nil, session: String? = nil, exported: Bool = false
        ) {
            self.id = id
            self.parent = parent
            self.recipe = recipe
            self.created = created
            self.updated = updated
            self.kind = kind
            self.label = label
            self.session = session
            self.exported = exported
        }
    }

    public private(set) var head: String
    /// In creation order: a node always comes after its parent.
    public private(set) var nodes: [Node]

    /// A new history: the original, and, when Photos already holds an edit, that edit as its child.
    public init(current: Document = .blank, now: Date = Date()) {
        let root = Node(
            id: Self.original, parent: nil, recipe: .blank, created: now, updated: now, kind: .original)
        nodes = [root]
        head = Self.original
        if current != .blank {
            let node = Node(
                id: Self.newID(), parent: Self.original, recipe: current, created: now, updated: now, kind: .imported)
            nodes.append(node)
            head = node.id
        }
    }

    /// A new history whose original is `original` rather than the blank document (a timeline's: itself as it was
    /// made, named and framed, with nothing in it), and `current`, when it differs, as its child.
    public init(original: Document, current: Document? = nil, now: Date = Date()) {
        self.init(now: now)
        update(Self.original) { $0.recipe = original }
        if let current, current != original {
            let node = Node(
                id: Self.newID(), parent: Self.original, recipe: current, created: now, updated: now, kind: .imported)
            nodes.append(node)
            head = node.id
        }
    }

    /// The original's document replaced (a history begun from the blank one, given its real start), and every
    /// unnamed, unexported version that now holds what its parent holds folded into it: its children moved up, the
    /// head with it.
    public mutating func replaceOriginal(_ original: Document) {
        update(Self.original) { $0.recipe = original }
        var i = 1
        while i < nodes.count {
            let n = nodes[i]
            if let parent = n.parent.flatMap(node), parent.recipe == n.recipe, n.label == nil, !n.exported {
                for c in nodes.indices where nodes[c].parent == n.id { nodes[c].parent = parent.id }
                if head == n.id { head = parent.id }
                nodes.remove(at: i)
            } else {
                i += 1
            }
        }
    }

    public func node(_ id: String) -> Node? { nodes.first { $0.id == id } }
    public var headNode: Node { node(head)! }

    public func children(of id: String) -> [Node] { nodes.filter { $0.parent == id } }

    /// What `commit` did.
    public enum Outcome: Equatable, Sendable {
        /// Nothing changed since the base: the head moved there, or stayed.
        case unchanged
        /// Folded into the head checkpoint.
        case amended
        /// Folded back to where the step began: the step is gone.
        case undone
        /// A new node.
        case added(forked: Bool)
    }

    /// Records `recipe`, edited from `base`, as the new head.
    @discardableResult
    /// A history kept elsewhere (a photo on the server, docs/SYNC.md), as it was read: `nodes` in creation order,
    /// a root first; `head` one of them, else the last.
    public init(nodes: [Node], head: String) {
        let nodes = nodes.isEmpty
            ? [Node(id: Self.original, parent: nil, recipe: .blank, created: Date(), updated: Date(), kind: .original)]
            : nodes
        self.nodes = nodes
        self.head = nodes.contains { $0.id == head } ? head : nodes.last!.id
    }

    @discardableResult
    public mutating func commit(
        _ recipe: Document, base: String, checkpoint: Bool, session: String?, now: Date = Date()
    ) -> Outcome {
        guard let baseNode = node(base) else { return .unchanged }
        let forked = base != head
        if baseNode.recipe == recipe {
            head = base
            // A save the person asked for seals the checkpoint it would have folded into.
            if !checkpoint, amendable(base: base, session: session, now: now) { update(base) { $0.kind = .save } }
            return .unchanged
        }
        if !forked, amendable(base: base, session: session, now: now), continues(recipe) {
            let parent = baseNode.parent!
            if node(parent)?.recipe == recipe {
                nodes.removeAll { $0.id == base }
                head = parent
                return .undone
            }
            update(base) {
                $0.recipe = recipe
                $0.updated = now
                $0.kind = checkpoint ? .auto : .save
            }
            return .amended
        }
        let n = Node(
            id: Self.newID(), parent: base, recipe: recipe, created: now, updated: now,
            kind: checkpoint ? .auto : .save, session: session)
        nodes.append(n)
        head = n.id
        prune()
        return .added(forked: forked)
    }

    /// May a save fold into the head? Only this session's own recent, unlabelled, unexported checkpoint that nothing
    /// has branched from.
    private func amendable(base: String, session: String?, now: Date) -> Bool {
        let h = headNode
        return h.id == base && h.kind == .auto && session != nil && h.session == session && h.label == nil
            && !h.exported && children(of: h.id).isEmpty && now.timeIntervalSince(h.created) < Self.amendWindow
    }

    /// Does the new recipe go on adjusting a setting the head step already adjusted? Then it belongs to that step, with
    /// whatever else changed in the same pause.
    private func continues(_ recipe: Document) -> Bool {
        let h = headNode
        guard let parent = h.parent.flatMap(node) else { return false }
        let before = Document.changed(from: parent.recipe, to: h.recipe)
        return !before.isDisjoint(with: Document.changed(from: h.recipe, to: recipe))
    }

    /// A new branch from the original: `change` made to it first, as a step named `label`, then every step on the
    /// way from the original to `from` made again, each with `change` too; the branch's last step becomes the head.
    /// The steps `from` was reached by stay as they were. A step that `change` leaves the same as the one before it
    /// is not repeated. For the server's masks (the owner, 2026-12-18: "a new history branch that starts at the
    /// original photo, then applies the masks, then everything else that has been applied after that when the mask
    /// was requested"). Returns the new head, or nil where `from` isn't in the history.
    @discardableResult
    public mutating func branch(from: String, label: String, now: Date = Date(), change: (Document) -> Document) -> String? {
        guard node(from) != nil else { return nil }
        var path: [Node] = []
        var at = node(from)
        while let n = at, n.parent != nil {
            path.insert(n, at: 0)
            at = n.parent.flatMap(node)
        }
        guard let root = at else { return nil }
        var parent = root.id, last = root.recipe
        let first = change(root.recipe)
        if first != last {
            let n = Node(id: Self.newID(), parent: parent, recipe: first, created: now, updated: now, kind: .save, label: label)
            nodes.append(n)
            (parent, last) = (n.id, first)
        }
        for step in path {
            let recipe = change(step.recipe)
            guard recipe != last else { continue }
            let n = Node(id: Self.newID(), parent: parent, recipe: recipe, created: now, updated: now, kind: .save)
            nodes.append(n)
            (parent, last) = (n.id, recipe)
        }
        head = parent
        prune()
        return parent
    }

    /// Makes `id` current (nothing is removed) and returns its recipe.
    @discardableResult
    public mutating func checkout(_ id: String) -> Document? {
        guard let n = node(id) else { return nil }
        head = id
        return n.recipe
    }

    /// Every node after `id`, on every branch, in creation order. Not `id` itself.
    public func after(_ id: String) -> [Node] {
        var inside: Set<String> = [id]
        var out: [Node] = []
        for n in nodes where n.parent.map(inside.contains) ?? false {
            inside.insert(n.id)
            out.append(n)
        }
        return out
    }

    /// Deletes everything after `id` and makes it current. On the original this is the reset. Returns how many
    /// versions went and the names among them.
    @discardableResult
    public mutating func deleteAfter(_ id: String) -> (count: Int, labels: [String]) {
        guard node(id) != nil else { return (0, []) }
        let gone = after(id)
        let ids = Set(gone.map(\.id))
        nodes.removeAll { ids.contains($0.id) }
        head = id
        return (gone.count, gone.compactMap(\.label))
    }

    /// Every version's document changed in place, no version added: for what a document leaned on and must now hold itself
    /// (a timeline's grades, when their clip's changes: Cut's `keepGrades`).
    public mutating func rewrite(_ change: (Document) -> Document) {
        for i in nodes.indices { nodes[i].recipe = change(nodes[i].recipe) }
    }

    public mutating func setLabel(_ id: String, _ label: String?) {
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        update(id) { $0.label = trimmed?.isEmpty == false ? trimmed : nil }
    }

    /// The head was saved to Photos.
    public mutating func markExported() {
        update(head) {
            $0.exported = true
            if $0.kind == .auto { $0.kind = .save }
        }
    }

    /// Past `maxNodes`, squash the oldest node that carries nothing worth keeping (not the original, the head, a
    /// label, an export, or a fork point) into its only child. Recipes are whole, so the child needs no change.
    private mutating func prune() {
        while nodes.count > Self.maxNodes {
            guard let i = nodes.firstIndex(where: { n in
                n.kind != .original && n.id != head && n.label == nil && !n.exported && children(of: n.id).count == 1
            }) else { return }
            let gone = nodes.remove(at: i)
            if let c = nodes.firstIndex(where: { $0.parent == gone.id }) { nodes[c].parent = gone.parent }
        }
    }

    private mutating func update(_ id: String, _ change: (inout Node) -> Void) {
        if let i = nodes.firstIndex(where: { $0.id == id }) { change(&nodes[i]) }
    }

    static func newID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
    }
}

// MARK: Settings, as the editor presents them

/// One control, as a person sees it: what a step adjusted, and how a step is summarised.
public enum Setting {
    /// The settings that differ between two recipes. Temperature and tint are one white balance; a grading wheel's
    /// hue and strength are one colour.
    public static func changed(from a: EditRecipe, to b: EditRecipe) -> Set<String> {
        Set(differences(from: a, to: b).map(\.setting))
    }

    /// "Exposure +0.30 EV · Whites −12": what a step did, in the order the tools show it, at most `limit` settings.
    public static func summary(from a: EditRecipe, to b: EditRecipe, limit: Int = 3) -> String {
        let d = differences(from: a, to: b)
        if d.isEmpty { return "No changes" }
        var seen = Set<String>()
        let unique = d.filter { seen.insert($0.setting).inserted }
        let shown = unique.prefix(limit).map(\.text)
        let more = unique.count - shown.count
        return (shown + (more > 0 ? ["\(more) more"] : [])).joined(separator: " · ")
    }

    struct Difference {
        let setting: String
        let text: String
    }

    static func differences(from a: EditRecipe, to b: EditRecipe) -> [Difference] {
        var out: [Difference] = []
        func number(_ setting: String, _ label: String, _ x: Double, _ y: Double, _ format: (Double) -> String) {
            if x != y { out.append(Difference(setting: setting, text: "\(label) \(format(y))")) }
        }
        let plain = { (v: Double) in signed(v, decimals: 0) }
        for text in geometryWords(from: a.geometry ?? Geometry(), to: b.geometry ?? Geometry()) {
            out.append(Difference(setting: "geometry", text: text))
        }
        if a.cameraToneMap != b.cameraToneMap {
            out.append(Difference(setting: "cameraToneMap", text: "ProRAW tone map \(b.cameraToneMap ? "on" : "off")"))
        }
        number("exposure", "Exposure", a.exposure, b.exposure) { "\(signed($0, decimals: 2)) EV" }
        number("contrast", "Contrast", a.contrast, b.contrast, plain)
        number("highlights", "Highlights", a.highlights, b.highlights, plain)
        number("shadows", "Shadows", a.shadows, b.shadows, plain)
        number("whites", "Whites", a.whites, b.whites, plain)
        number("blacks", "Blacks", a.blacks, b.blacks, plain)
        let (pa, pb) = (a.presence ?? Presence(), b.presence ?? Presence())
        number("texture", "Texture", pa.texture, pb.texture, plain)
        number("clarity", "Clarity", pa.clarity, pb.clarity, plain)
        number("dehaze", "Dehaze", pa.dehaze, pb.dehaze, plain)
        let (da, db) = (a.detail ?? Detail(), b.detail ?? Detail())
        number("detail.sharpenAmount", "Sharpening", da.sharpenAmount, db.sharpenAmount) { "\(Int($0.rounded()))" }
        number("detail.sharpenRadius", "Sharpening radius", da.sharpenRadius, db.sharpenRadius) { String(format: "%.1f px", $0) }
        number("detail.denoiseLuminance", "Noise reduction", da.denoiseLuminance, db.denoiseLuminance) { "\(Int($0.rounded()))" }
        number("detail.denoiseChroma", "Colour noise reduction", da.denoiseChroma, db.denoiseChroma) { "\(Int($0.rounded()))" }
        // Lens blur and haze by distance, as the web's `describeChanges` words them (web/src/lib/state/edit-view.ts).
        let (ba, bb) = (a.lensBlur?.amount ?? 0, b.lensBlur?.amount ?? 0)
        let whole = { (v: Double) in "\(Int(v.rounded()))" }
        if (ba == 0) != (bb == 0) {
            out.append(Difference(setting: "lensBlur", text: bb != 0 ? "Lens blur \(whole(bb))" : "No lens blur"))
        } else if let la = a.lensBlur, let lb = b.lensBlur {
            number("lensBlur", "Lens blur", ba, bb, whole)
            number("lensBlur.focus", "Focus distance", la.focus, lb.focus, whole)
            number("lensBlur.range", "Depth of field", la.range, lb.range, whole)
        }
        number("haze", "Haze", a.haze, b.haze, plain)
        // As the web's history words them (web/src/lib/state/history-words.ts).
        if (a.lens == nil) != (b.lens == nil) {
            out.append(Difference(setting: "lens", text: "Lens correction \(b.lens == nil ? "off" : "on")"))
        } else if a.lens != b.lens {
            out.append(Difference(setting: "lens", text: "Lens correction adjusted"))
        }
        if a.defringe != b.defringe {
            out.append(Difference(setting: "defringe", text: b.defringe == nil ? "No defringe" : "Defringe adjusted"))
        }
        if b.spots.count > a.spots.count {
            let n = b.spots.count - a.spots.count
            out.append(Difference(setting: "spots", text: n == 1 ? "Spot added" : "\(n) spots added"))
        } else if b.spots.count < a.spots.count {
            let n = a.spots.count - b.spots.count
            out.append(Difference(setting: "spots", text: n == 1 ? "Spot removed" : "\(n) spots removed"))
        } else if a.spots != b.spots {
            out.append(Difference(setting: "spots", text: "Spots adjusted"))
        }
        if a.masksFrom != b.masksFrom {
            out.append(Difference(setting: "masksFrom", text: b.masksFrom == "server" ? "Your server's masks" : "The iPhone's own masks"))
        }
        out += maskDifferences(from: a.masks, to: b.masks)
        if (a.negative == nil) != (b.negative == nil) {
            out.append(Difference(setting: "negative", text: b.negative == nil ? "Positive" : "Film negative"))
        } else if a.negative != b.negative {
            out.append(Difference(setting: "negative", text: "Negative adjusted"))
        }
        if a.lut?.id != b.lut?.id {
            out.append(Difference(setting: "lut", text: b.lut.map { "LUT \($0.name)" } ?? "No LUT"))
        } else if let lut = b.lut, a.lut != lut {
            out.append(Difference(setting: "lut", text: "LUT \(lut.name) adjusted"))
        }
        if a.whiteBalance != b.whiteBalance {
            let text = b.whiteBalance.map { "White balance \(Int($0.temperature.rounded())) K, tint \(signed($0.tint, decimals: 0))" }
                ?? "White balance as shot"
            out.append(Difference(setting: "whiteBalance", text: text))
        }
        // The web's words (edit-view.ts): the camera profile the file carries, or the camera's matrix.
        if a.cameraProfile != b.cameraProfile {
            out.append(Difference(setting: "cameraProfile", text: b.cameraProfile != nil ? "The file’s camera profile" : "Camera matrix"))
        }
        if a.curve != b.curve { out.append(Difference(setting: "curve", text: "Curve")) }
        number("perChannel", "Rendering X", a.perChannel, b.perChannel) { "\(Int($0.rounded()))" }
        number("toWhite", "Rendering Y", a.toWhite, b.toWhite) { "\(Int($0.rounded()))" }
        number("gamutMap", "Out-of-gamut colour", a.gamutMap, b.gamutMap) { $0 < 0.5 ? "clip" : "\(Int($0.rounded()))" }
        number("saturation", "Saturation", a.saturation, b.saturation, plain)
        number("vibrance", "Vibrance", a.vibrance, b.vibrance, plain)
        for (i, name) in bandNames.enumerated() {
            let x = a.mixer.bands[i], y = b.mixer.bands[i]
            number("mixer.\(i).hue", "\(name) hue", x.hue, y.hue, plain)
            number("mixer.\(i).saturation", "\(name) saturation", x.saturation, y.saturation, plain)
            number("mixer.\(i).luminance", "\(name) luminance", x.luminance, y.luminance, plain)
        }
        let fromPrimaries = a.primaries ?? Primaries(), toPrimaries = b.primaries ?? Primaries()
        let primaries: [(String, String, KeyPath<Primaries, Double>)] = [
            ("redHue", "Red hue", \.redHue), ("redSaturation", "Red strength", \.redSaturation),
            ("greenHue", "Green hue", \.greenHue), ("greenSaturation", "Green strength", \.greenSaturation),
            ("blueHue", "Blue hue", \.blueHue), ("blueSaturation", "Blue strength", \.blueSaturation),
        ]
        for (key, label, path) in primaries {
            number("primaries.\(key)", label, fromPrimaries[keyPath: path], toPrimaries[keyPath: path], plain)
        }
        let wheels: [(String, KeyPath<ColorGrading, GradeWheel>)] = [
            ("Shadows", \.shadows), ("Midtones", \.midtones), ("Highlights", \.highlights), ("Global", \.global),
        ]
        for (name, path) in wheels {
            let x = a.grading[keyPath: path], y = b.grading[keyPath: path]
            if x.hue != y.hue || x.saturation != y.saturation {
                out.append(Difference(setting: "grading.\(name).colour", text: "\(name) grade"))
            }
            number("grading.\(name).luminance", "\(name) grade luminance", x.luminance, y.luminance, plain)
        }
        number("grading.blending", "Grade blending", a.grading.blending, b.grading.blending) { "\(Int($0.rounded()))" }
        number("grading.balance", "Grade balance", a.grading.balance, b.grading.balance, plain)
        // The channels, in the web's words (state/channels.ts).
        let (fromChannels, toChannels) = (a.channels ?? Channels(), b.channels ?? Channels())
        if fromChannels.sentence != toChannels.sentence {
            let words = toChannels.sentence.joined(separator: ", ")
            out.append(Difference(setting: "channels", text: words.isEmpty ? "Channels in their places" : words))
        }
        if fromChannels.stage != toChannels.stage {
            out.append(Difference(
                setting: "channels.stage",
                text: toChannels.stage == .photosites ? "Channels on the photosites" : "Channels on the finished picture"))
        }
        if fromChannels.fill != toChannels.fill || fromChannels.background != toChannels.background {
            let gone = fromChannels.fill && !toChannels.fill
            out.append(Difference(setting: "channels.background", text: gone ? "No background fill" : "Background colour"))
        }
        number("grain", "Grain", a.grain?.amount ?? 0, b.grain?.amount ?? 0) { "\(Int($0.rounded()))" }
        number("grain.size", "Grain size", a.grain?.size ?? 50, b.grain?.size ?? 50) {
            "\(Int(Grain.microns(size: $0).rounded())) µm"
        }
        if (a.monochrome == nil) != (b.monochrome == nil) {
            out.append(Difference(setting: "monochrome", text: b.monochrome == nil ? "Colour" : "Black and white"))
        } else if let x = a.monochrome, let y = b.monochrome {
            if x.film != y.film {
                out.append(Difference(setting: "monochrome.film", text: filmNames[y.film] ?? "Stock \(y.film)"))
            }
            if x.developer != y.developer {
                out.append(Difference(setting: "monochrome.developer", text: "Developer \(y.developer)"))
            }
            if x.development != y.development {
                out.append(Difference(
                    setting: "monochrome.development", text: "Development N\(signed(y.development, decimals: 1))"))
            }
            if x.process != y.process {
                out.append(Difference(
                    setting: "monochrome.process", text: "Print \(y.process.isEmpty ? "silver gelatin" : y.process)"))
            }
            if x.light != y.light {
                out.append(Difference(setting: "monochrome.light", text: lightNames[y.light] ?? "Light \(y.light)"))
            }
            if x.filter != y.filter {
                out.append(Difference(
                    setting: "monochrome.filter",
                    text: y.filter == "none" ? "No filter" : "\(y.filter.prefix(1).uppercased())\(y.filter.dropFirst()) filter"))
            }
        }
        if (a.film == nil) != (b.film == nil) {
            out.append(Difference(setting: "film", text: b.film == nil ? "No film rendering" : "Colour film"))
        } else if let x = a.film, let y = b.film {
            number("film.amount", "Film", x.amount, y.amount) { "\(Int($0.rounded())) %" }
            number("film.interlayer", "Interlayer effects", x.interlayer, y.interlayer) { "\(Int($0.rounded()))" }
            number("film.halation", "Halation", x.halation, y.halation) { "\(Int($0.rounded()))" }
            // A colour stock and its light, in the web's words (edit-view.ts).
            if x.stock != y.stock {
                out.append(Difference(setting: "film.stock", text: y.stock.isEmpty ? "No stock" : "Stock \(y.stock)"))
            }
            if x.light != y.light {
                out.append(Difference(setting: "film.light", text: lightNames[y.light] ?? "Light \(y.light)"))
            }
        }
        if (a.grain?.layered ?? false) != (b.grain?.layered ?? false) {
            out.append(Difference(setting: "grain.layered", text: b.grain?.layered == true ? "Grain per dye layer" : "One grain"))
        }
        return out
    }

    /// "Straightened +2.5°", "Cropped", "Turned": what a geometry change did, in the crop tool's words (the web's
    /// `describeGeometry`, edit-view.ts). Crop, straighten and keystone are one setting, as the server's history
    /// groups them.
    static func geometryWords(from a: Geometry, to b: Geometry) -> [String] {
        var out: [String] = []
        if b.isIdentity && !a.isIdentity { return ["Crop and straighten reset"] }
        if a.pane != b.pane {
            // What the crop, the straighten and the rest do around a pane placed or taken away is part of it.
            guard let was = a.pane else { return ["Cropped with a frame in the view"] }
            guard let now = b.pane else { return ["Frame removed"] }
            var same = now
            same.arc = was.arc
            return [same == was ? now.arc.map { $0 == 0 ? "Frame flat" : $0 == 100 ? "Frame curved" : "Arc \(signed($0, decimals: 0))" } ?? "Arc automatic" : "Frame changed"]
        }
        if a.rotate % 4 != b.rotate % 4 { out.append("Turned") }
        if a.flip != b.flip { out.append(b.flip ? "Mirrored" : "Mirroring undone") }
        if a.angle != b.angle { out.append("Straightened \(signed(b.angle, decimals: 1))°") }
        if a.vertical != b.vertical { out.append("Vertical \(signed(b.vertical, decimals: 0))") }
        if a.horizontal != b.horizontal { out.append("Horizontal \(signed(b.horizontal, decimals: 0))") }
        if a.aspect != b.aspect { out.append("Aspect \(signed(b.aspect, decimals: 0))") }
        let (ca, cb) = (a.crop, b.crop)
        let moved = abs(ca.left - cb.left) + abs(ca.top - cb.top) + abs(ca.right - cb.right) + abs(ca.bottom - cb.bottom) > 1e-6
        // Straightening resizes the crop by itself; only a crop nobody else explains is "Cropped".
        if moved && out.isEmpty { out.append("Cropped") }
        return out
    }

    static let bandNames = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]
    /// Black and white's film types and lights, as History names them.
    static let filmNames = [
        "panchromatic": "Panchromatic", "panchromatic-extended": "Extended red", "orthochromatic": "Orthochromatic",
        "blue-sensitive": "Blue-sensitive",
    ]
    static let lightNames = [
        "daylight": "Daylight", "tungsten": "Tungsten light", "white-balance": "Light from white balance",
    ]
}

/// "Gradient exposure −1.00 EV", "Brush mask added": a mask layer is named by what its mask covers (the web's
/// `describeMasks`, web/src/lib/state/edit-view.ts).
func maskDifferences(from: [MaskLayer], to: [MaskLayer]) -> [Setting.Difference] {
    let labels = [
        "subject": "Subject", "skin": "Skin", "face-skin": "Face skin", "body-skin": "Body skin", "hair": "Hair",
        "clothes": "Clothes", "depth": "Depth", "sky": "Sky", "brush": "Brush", "gradient": "Gradient", "color": "Colour range",
    ]
    func name(_ m: MaskLayer) -> String {
        let n = "\(m.invert ? "not " : "")\((labels[m.mask] ?? MaskLayer.person(m.mask).map { "Person \($0)" } ?? m.mask).lowercased())"
        return n.prefix(1).uppercased() + n.dropFirst()
    }
    func plain(_ v: Double) -> String { String(format: "%.0f", v.rounded()) }
    let controls: [(String, (MaskLayer) -> Double, (Double) -> String)] = [
        ("amount", \.amount, { "\(plain($0)) %" }),
        ("exposure", \.exposure, { "\(signed($0, decimals: 2)) EV" }),
        ("contrast", \.contrast, { signed($0, decimals: 0) }),
        ("highlights", \.highlights, { signed($0, decimals: 0) }),
        ("shadows", \.shadows, { signed($0, decimals: 0) }),
        ("whites", \.whites, { signed($0, decimals: 0) }),
        ("blacks", \.blacks, { signed($0, decimals: 0) }),
        ("saturation", \.saturation, { signed($0, decimals: 0) }),
        ("temperature", \.temperature, { signed($0, decimals: 0) }),
        ("tint", \.tint, { signed($0, decimals: 0) }),
        ("sharpness", \.sharpness, { signed($0, decimals: 0) }),
        ("noise reduction", \.noise, { signed($0, decimals: 0) }),
        // The web's MASK_CONTROLS has no words for a layer's edge yet; these follow its panel's formats.
        ("edge width", { $0.edge?.width ?? 0 }, { plain($0) }),
        ("edge feather", { $0.edge?.feather ?? 100 }, { "\(plain($0)) %" }),
        ("edge shift", { $0.edge?.shift ?? 0 }, { v in v < 0 ? "\(plain(-v)) in" : v > 0 ? "\(plain(v)) out" : "0" }),
        // Nor for a depth layer's band; these are its sliders' names.
        ("near edge", { $0.range?.to ?? 100 }, { plain($0) }),
        ("far edge", { $0.range?.from ?? 0 }, { plain($0) }),
        ("distance feather", { $0.range?.feather ?? 0 }, { plain($0) }),
    ]
    // A layer's curve less Highlights' and Shadows' points, which have their own words (the web's `layerCurve`).
    func ownCurve(_ m: MaskLayer) -> [CurvePoint] { m.curve.filter { !MaskLayer.isAnchor($0.x) } }
    var out: [Setting.Difference] = []
    for (i, m) in to.enumerated() {
        guard i < from.count, from[i].mask == m.mask else {
            out.append(Setting.Difference(setting: "masks", text: "\(name(m)) mask added"))
            continue
        }
        let was = from[i]
        if was.invert != m.invert { out.append(Setting.Difference(setting: "masks", text: "\(name(m)) mask inverted")) }
        for (label, get, show) in controls where abs(get(was) - get(m)) > 1e-9 {
            out.append(Setting.Difference(setting: "masks", text: "\(name(m)) \(label) \(show(get(m)))"))
        }
        if ownCurve(was) != ownCurve(m) { out.append(Setting.Difference(setting: "masks", text: "\(name(m)) curve edited")) }
        if was.mixer != m.mixer { out.append(Setting.Difference(setting: "masks", text: "\(name(m)) colour mixer")) }
        if was.gradient != m.gradient { out.append(Setting.Difference(setting: "masks", text: "\(name(m)) shape moved")) }
        if was.color != m.color { out.append(Setting.Difference(setting: "masks", text: "\(name(m)) colours adjusted")) }
        if m.strokes.count > was.strokes.count {
            out.append(Setting.Difference(setting: "masks", text: "\(name(m)) mask painted"))
        } else if m.strokes.count < was.strokes.count {
            out.append(Setting.Difference(setting: "masks", text: m.strokes.isEmpty ? "\(name(m)) brush strokes cleared" : "\(name(m)) stroke undone"))
        }
    }
    if from.count > to.count {
        let n = from.count - to.count
        out.append(Setting.Difference(setting: "masks", text: n == 1 ? "Mask removed" : "\(n) masks removed"))
    }
    return out
}

/// A minus sign, as typeset text has; a plus on positive values; zero bare.
func signed(_ v: Double, decimals: Int) -> String {
    let scale = pow(10, Double(decimals))
    let r = (v * scale).rounded() / scale
    let text = String(format: "%.\(decimals)f", abs(r))
    return r > 0 ? "+" + text : r < 0 ? "−" + text : text
}
