// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The app's two pages, as Tonalité's: Home (web/src/routes/+page.svelte) and the editor, laid out as the web editor's
// phone surface (web/src/lib/surfaces/EditorSurface.svelte and phone/: TopBar, OnPhoto, ToolSheet, ToolStrip):
//
//   ┌──────────────────────────────┐
//   │ ‹  name · Saved      ↶  ↷  ⤒ │  top bar, 48: back, the photo's name and whether it is saved, undo, redo, export
//   ├──────────────────────────────┤
//   │ ┌loupe┐       ▁▃▅▂  ⛶        │  the loupe at the top left; at the right a column — the photo alone, the
//   │ └─────┘              ▥        │  histogram (opening to the column's left), the loupe, View
//   │           PHOTO      ⌕        │
//   │                      ◉        │
//   ├──────────────────────────────┤
//   │ Colour                       │  the open group: its name, its tools as tabs,
//   │ [White balance]  Mixer       │  slider rows of 56, and a 40-point gutter on the thumb's side
//   │ Temperature          5200 K  │  that scrolls them (Settings → Hand)
//   │ ━━━━━━━━━━━●━━━━━━━━━━━━━━  ┃ │
//   ├──────────────────────────────┤
//   │          ☀ Light   ◎ Colour  │  the tool strip, 60, against the hand's edge (Settings → Hand)
//   └──────────────────────────────┘
//
// On its side: the photo, then a column with the bar and the sheet, then the strip as a column at the edge; the other
// way round for the left hand (Settings → Hand).
//
// The keyboard moves nothing: it comes up over the strip and the sheet, and the sheet lifts only the row being typed in
// to just above it, over the foot of the photo, its top cut off (the owner's note, 2026-12-10; `ToolSheet`).

import Decode
import Develop
import History
import PhotosUI
import Render
import SwiftUI

struct ContentView: View {
    @State private var navigation = HomeNavigation.shared
    @State private var model = EditorModel()
    @Bindable private var inbox = SharedInbox.shared
    @Bindable private var settings = AppSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: PhotosPickerItem?
    @State private var choosing = false
    @State private var tool = Tool.light
    @State private var toolsHidden = false
    /// The photo alone: nothing on it, and no sheet (Tonalité's `clean`). Leaving it puts the tools back as they were.
    @State private var clean = false
    /// Where a finger is taking the loupe, before it lifts (PhotoGestures).
    @State private var loupeMoving: CGPoint?
    @State private var toolsBeforeClean = false
    /// The sheet's share of the screen's height, upright: kept between launches, as the person last left it (the
    /// owner, 2026-12-19: it went back to its default each time the app was opened anew).
    @AppStorage("toolSheetShare") private var sheetShare = 0.30
    @State private var exporting = false
    @State private var viewing = false
    /// The keyboard's top edge, in the window's points; the foot of the screen while it is down.
    @State private var keyboardTop = CGFloat.infinity
    @Environment(\.displayScale) private var displayScale
    /// How the screen is held: sideways, at which end the island is.
    @State private var held = UIInterfaceOrientation.portrait

    private var editing: Bool { model.phase == .showing || model.phase == .saving }
    /// The crop tool is open on the photo (Tonalité's `cropping`): the crop is drawn on it, at fit.
    private var cropping: Bool { editing && !toolsHidden && !clean && tool == .crop }
    /// The Retouch tool is open: its spots show on the photo, and a tap with a kind armed adds one.
    private var retouching: Bool { editing && !toolsHidden && !clean && tool == .retouch }
    /// The Masks tool is open: a gradient's handles show on the photo, the brush paints, Show draws the mask.
    private var masking: Bool { editing && !toolsHidden && !clean && tool == .masks }

    var body: some View {
        ZStack {
            // Where the keyboard leaves room: this gives way to it, and the editor stays where it is.
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { keyboardTop = $0 }
            page
        }
        .watchesHeld { held = $0 }
        .photosPicker(isPresented: $choosing, selection: $selection, matching: .images, photoLibrary: .shared())
        .alert("Tonalité", isPresented: Binding(
            get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.notice ?? "")
        }
        .sheet(isPresented: Binding(get: { model.conflict != nil }, set: { if !$0 { model.keepConflictLater() } })) {
            if let conflict = model.conflict {
                ConflictSheet(conflict: conflict, model: model).presentationDetents([.medium, .large])
            }
        }
        .sheet(isPresented: $exporting) {
            ExportSheet(model: model).presentationDetents([.large])
        }
        .sheet(isPresented: $viewing) {
            ViewSheet(model: model)
        }
        .onChange(of: scenePhase) { _, phase in
            // A develop stopped in the background, or by the app being closed, goes on from its checkpoint when the app
            // comes back (Capture's Develop.swift).
            Takes.scene(active: phase == .active)
            switch phase {
            case .active:
                model.returnedToScreen()
            default:
                // Leaving the screen saves what is in progress, as leaving the page does in Tonalité, and keeps the
                // thumbnail while the GPU may still be used.
                model.saveNow()
                if phase == .inactive { model.keepThumbnail() }
            }
        }
        // The step of the phone's own test under way, over every page (PhoneTestView.swift).
        .phoneTestHost("app")
        // Every touch, seen and let through: fine mode ends when the person moves on (Touches.swift).
        .background(TouchWatcher())
        .preferredColorScheme(.dark)
        .tint(Color.pick)
    }

    /// Home, or the editor; the keyboard comes up over them and moves neither (`keyboardTop`, `ToolSheet`).
    private var page: some View {
        GeometryReader { geometry in
            let longEdge = Int((max(geometry.size.width, geometry.size.height) * displayScale).rounded(.up))
            Group {
                if model.phase == .empty {
                    HomeView(
                        choose: { choosing = true },
                        open: { navigation.backToCamera = false; model.openRecent($0, longEdge: longEdge, list: RecentStore.shared.entries.map(\.key)) },
                        openFile: { navigation.backToCamera = false; model.forgetList(); model.receive($0, longEdge: longEdge) },
                        grade: { navigation.backToCamera = false; model.forgetList(); model.grade($0, longEdge: longEdge) },
                        openServer: { navigation.backToCamera = false; model.forgetList(); model.openServer(key: $0, fileName: $1, longEdge: longEdge) })
                } else {
                    editor(geometry)
                }
            }
            .background(Color.ground.ignoresSafeArea())
            .onChange(of: model.phase == .empty) { _, home in ShotPreviews.Maker.shared.editing = !home }
            // The tool last chosen in each group, which the strip opens it on (the web's 5980102).
            .onChange(of: tool) { _, t in t.group.lastTool = t }
            // A film's frame opened on a tool a film has not: on the first of its group.
            .onChange(of: model.grading != nil) { _, film in
                if film, !tool.onFilm { tool = tool.group.opens(onFilm: true) }
            }
            .onChange(of: selection) { _, item in
                guard let item else { return }
                selection = nil
                navigation.backToCamera = false
                model.forgetList()
                model.open(item, longEdge: longEdge)
            }
            // A photo shared from another app: now, or as the app opens with it.
            .onChange(of: inbox.pending) { _, _ in receive(longEdge) }
            .onAppear { receive(longEdge) }
            #if DEBUG
            .task {
                await model.openForTesting(longEdge: longEdge)
                if let name = ProcessInfo.processInfo.arguments.firstIndex(of: "-TonaliteTool")
                    .map({ ProcessInfo.processInfo.arguments[$0 + 1] }), let t = Tool(rawValue: name) {
                    tool = t
                }
                if let sheet = ProcessInfo.processInfo.arguments.firstIndex(of: "-TonaliteSheet")
                    .map({ ProcessInfo.processInfo.arguments[$0 + 1] }) {
                    try? await Task.sleep(for: .seconds(2))
                    if sheet == "export" { exporting = true }
                    if sheet == "view" { viewing = true }
                }
            }
            #endif
        }
        .ignoresSafeArea(.keyboard)
    }

    private func receive(_ longEdge: Int) {
        guard let url = inbox.pending else { return }
        inbox.pending = nil
        // A look's `.cube` file: into the LUTs, the photo left open.
        if url.pathExtension.lowercased() == "cube" { return model.receiveLut(url) }
        navigation.backToCamera = false
        exporting = false
        viewing = false
        setClean(false)
        model.forgetList()
        model.receive(url, longEdge: longEdge)
    }

    private func editor(_ geometry: GeometryProxy) -> some View {
        let landscape = geometry.size.width > geometry.size.height
        return Group {
            if landscape {
                // The tools on the hand's side (Settings → Hand): the strip at that edge, the column, then the photo, which has all
                // the rest, from the screen's top to its foot. With no tool open the column is the bar's buttons alone, one over the
                // other (the owner, 2026-12-29: "poor use of space in the photo editor in landscape": 272 points of it empty, and
                // the photo 414 wide of the screen's 874).
                let left = settings.hand == .left
                let edges = sidewaysEdges(geometry.safeAreaInsets, held: held)
                let open = editing && !toolsHidden
                HStack(spacing: 0) {
                    if left { tools(geometry, open: open, edge: .leading, edges.leading) }
                    photo
                        // A tool's handles stay off the screen's foot, where a swipe is iOS's.
                        .padding(.bottom, open ? edges.bottom : 0)
                        .padding(left ? .trailing : .leading, left ? edges.trailing : edges.leading)
                        .background(Color.ground)
                        .goesBack(bySwipe: swipesBack) { goBack() }
                    if !left { tools(geometry, open: open, edge: .trailing, edges.trailing) }
                }
                .ignoresSafeArea()
            } else {
                VStack(spacing: 0) {
                    topBar
                    photo
                        .goesBack(bySwipe: swipesBack) { goBack() }
                    if editing && !toolsHidden {
                        ToolSheet(
                            model: model, tool: $tool, side: false, share: $sheetShare, screenHeight: geometry.size.height,
                            covered: covered(geometry, above: Metrics.strip))
                            .frame(height: geometry.size.height * sheetShare)
                    }
                    if editing { strip(vertical: false) }
                }
            }
        }
    }

    /// How much of the sheet the keyboard covers, the sheet ending `above` the editor's foot.
    private func covered(_ geometry: GeometryProxy, above: CGFloat) -> CGFloat {
        max(0, geometry.frame(in: .global).maxY - above - keyboardTop)
    }

    /// On its side: the strip against the hand's `edge`, `clear` points in, and beside it the column.
    private func tools(_ geometry: GeometryProxy, open: Bool, edge: Edge.Set, _ clear: CGFloat) -> some View {
        let strip = strip(vertical: true).padding(edge, clear).background(Color.strip)
        return HStack(spacing: 0) {
            if edge == .leading, editing { strip }
            Group {
                if open { column(geometry) } else { sideBar }
            }
            // Before there is a strip, the photo still opening, the column is what the edge is kept clear of.
            .padding(edge, editing ? 0 : clear)
            .background(Color.panel)
            if edge == .trailing, editing { strip }
        }
    }

    /// On its side with a tool open: the top bar and the group's sheet, beside the photo.
    private func column(_ geometry: GeometryProxy) -> some View {
        VStack(spacing: 0) {
            topBar
            ToolSheet(
                model: model, tool: $tool, side: true, share: $sheetShare, screenHeight: geometry.size.height,
                covered: covered(geometry, above: 0))
        }
        .padding(.bottom, geometry.safeAreaInsets.bottom)
        .frame(width: 272)
    }

    /// On its side with no tool open: the top bar's buttons, the way back at the top, what acts on the photo at the foot. The
    /// photo's name and whether it is saved are the bar's, a tool open; an edit saves itself.
    private var sideBar: some View {
        VStack(spacing: 4) {
            backButton
            neighbourButtons
            Spacer(minLength: 0)
            if editing { actionButtons }
        }
        .padding(.vertical, 12)
        .frame(width: Metrics.sideBar)
    }

    /// Tonalité's `setClean`: the photo alone hides every overlay and the tools; leaving it puts the tools back as
    /// they were.
    private func setClean(_ on: Bool) {
        guard on != clean else { return }
        if on {
            toolsBeforeClean = !toolsHidden
            toolsHidden = true
        } else if toolsBeforeClean {
            toolsHidden = false
        }
        clean = on
    }

    /// Home, or the camera the photo was opened from.
    private func goBack() {
        let camera = navigation.backToCamera
        navigation.backToCamera = false
        // The camera is over Home when Home is back.
        if camera { navigation.camera = true }
        model.closePhoto()
    }

    /// A swipe from the left edge of the photo goes back only where a finger there has nothing else to do: not zoomed or
    /// looking around, no tool that is used on the photo, no loupe to take along, no split's line.
    private var swipesBack: Bool {
        editing && !model.viewport.isZoomed && !model.looking && !model.loupeOn && !model.split && !cropping && !retouching && !masking
            && !model.painting && !model.pickingWhite && !model.pickingBase && !model.pickingFocus
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 4) {
            backButton
            neighbourButtons
            VStack(alignment: .leading, spacing: 0) {
                Text(model.filename ?? "Tonalité")
                    .font(.subheadline)
                    .foregroundStyle(Color.fg)
                    .lineLimit(1).truncationMode(.middle)
                if editing { statusLine }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if editing { actionButtons }
        }
        .padding(.horizontal, 4)
        .frame(minHeight: Metrics.bar)
        .background(Color.panel.ignoresSafeArea(edges: .top))
    }

    private var backButton: some View {
        Button(navigation.backToCamera ? "Back to the camera" : "Back to Tonalité", systemImage: "chevron.backward") {
            goBack()
        }
        .controlButton(.quiet)
    }

    /// The previous and next photo of the list it was opened from (the web's 5980102).
    @ViewBuilder private var neighbourButtons: some View {
        if !model.openedFrom.isEmpty {
            Button("Previous photo", systemImage: "chevron.left.2") { model.step(-1) }
                .controlButton(.quiet).disabled(model.neighbour(-1) == nil)
                .identified("photo.previous")
            Button("Next photo", systemImage: "chevron.right.2") { model.step(1) }
                .controlButton(.quiet).disabled(model.neighbour(1) == nil)
                .identified("photo.next")
        }
    }

    @ViewBuilder private var actionButtons: some View {
        Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
            .controlButton(.quiet).disabled(!model.canUndo)
        Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
            .controlButton(.quiet).disabled(!model.canRedo)
        // While a look is copied, Paste beside Undo (the web's 818c544).
        if let look = CopiedLook.shared.copied {
            Button("Paste", systemImage: "doc.on.clipboard") { model.paste(look) }
                .controlButton(.quiet).disabled(model.phase != .showing)
                .accessibilityLabel("Paste \(EditSection.describe(look.sections)), from \(look.from)")
                .identified("topbar.paste")
        }
        Button("Export", systemImage: "square.and.arrow.up") { exporting = true }
            .controlButton(.quiet).disabled(model.phase != .showing)
    }

    /// Whether the edit is saved; unsaved, a tap saves it.
    private var statusLine: some View {
        let (text, kind) = model.status
        // A RAW the phone decodes as the server does is a RAW and no more; one left to Core Image says so, since its
        // picture is not quite the server's (docs/DESIGN.md, "The RAW decode, the server's").
        let detail = model.info.map { info in
            let kind = !info.isRAW ? "Photo" : info.rawDecode == .apple ? "RAW, Apple’s decode" : "RAW"
            return "\(kind) · \(info.pixelWidth) × \(info.pixelHeight)"
        }
        return HStack(spacing: 0) {
            if kind == .unsaved {
                // As in Tonalité: the edit saves itself a few seconds after the last change; a tap saves it now.
                Button(text) { model.saveNow() }
                    .buttonStyle(.plain)
                    .underline(pattern: .dot)
                    .foregroundStyle(Color.fg)
                    .accessibilityHint("Saved by itself a few seconds after the last change. Tap to save now.")
            } else {
                Text(text).foregroundStyle(kind == .saved ? Color.fg2 : Color.fg)
            }
            if let detail { Text(verbatim: " · \(detail)").foregroundStyle(Color.muted) }
        }
        .font(.caption)
        .lineLimit(1)
        // "RAW, Apple’s decode" and a size don't fit a narrow phone at the caption's size: smaller before cut short.
        .minimumScaleFactor(0.7)
        .identified("status")
    }

    // MARK: Photo

    private var photo: some View {
        ZStack {
            Color.ground
            // With the camera's rendering: the edit and the camera's, each half the photo's place, across it when it
            // is wider than tall, else one over the other (Tonalité's PhotoView).
            GeometryReader { g in
                let across = g.size.width > g.size.height
                let layout = across ? AnyLayout(HStackLayout(spacing: 1)) : AnyLayout(VStackLayout(spacing: 1))
                layout {
                    editPane
                    if editing && model.showCamera { cameraPane }
                }
                .background(Color.line)
            }
            if editing { onPhoto }
            placeholder
            activity
        }
        .clipped()
        .onChange(of: cropping, initial: true) { _, on in model.cropping = on }
        .onChange(of: retouching, initial: true) { _, on in model.retouching = on }
        .onChange(of: masking, initial: true) { _, on in model.masking = on }
    }

    /// The edit: the photo, its gestures, the loupe, the split's line and the zoom.
    private var editPane: some View {
        ZStack {
            Color.ground
            if let renderer = model.renderer, editing || model.phase == .loading {
                PhotoCanvas(renderer: renderer)
            }
            if editing {
                PhotoGestures(model: model, loupeMoving: $loupeMoving)
                    .onGeometryChange(for: Double.self) { $0.size.height > 0 ? $0.size.width / $0.size.height : 1 } action: { model.lookAspect = $0 }
            }
            if cropping && !model.holding {
                if model.looking { FrameOverlay(model: model) } else { CropOverlay(model: model) }
            }
            if retouching && !model.holding { RetouchOverlay(model: model) }
            if masking && !model.holding, !model.painting, let i = model.maskSelected { MaskOverlay(model: model, index: i) }
            if editing && !clean { LoupeOverlay(model: model, moving: loupeMoving) }
            if editing && !clean && model.split { SplitLine(model: model) }
            if editing && !clean && model.holding { holdingLabel }
            if editing && !clean { zoomReadout }
            if editing && !clean && model.pickingWhite { WhitePickHint(model: model) }
            // An edit needing what the phone lacks isn't shown: what is missing, and how to go on.
            if editing && !model.incomplete.isEmpty { IncompleteEdit(model: model) }
        }
        .clipped()
    }

    /// The camera's own rendering, at the edit's zoom and position; the same gestures move both.
    private var cameraPane: some View {
        ZStack(alignment: .topLeading) {
            Color.ground
            if let camera = model.cameraRenderer { PhotoCanvas(renderer: camera) }
            PhotoGestures(model: model, loupeMoving: $loupeMoving)
                .accessibilityLabel("The camera's own rendering, at the edit's zoom and position")
            if model.cameraLoading {
                ProgressView().tint(Color.fg).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !clean {
                Text(model.cameraFrom == .appleDefault ? "Camera (Apple's rendering)" : "Camera")
                    .font(.caption).foregroundStyle(Color.fg)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.ground, in: RoundedRectangle(cornerRadius: Metrics.badgeRadius, style: .continuous))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .clipped()
    }

    /// What a held photo shows, named, as Tonalité's split names it.
    private var holdingLabel: some View {
        Text(model.comparedName)
            .font(.caption).foregroundStyle(Color.fg)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.ground, in: RoundedRectangle(cornerRadius: Metrics.badgeRadius, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 12)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Tonalité's OnPhoto: one column of buttons down the photo's right edge — the photo alone, the histogram, the
    /// loupe and View — with the histogram opening to the column's left. With everything hidden, one faint button in
    /// the same corner brings it all back.
    private var onPhoto: some View {
        @Bindable var model = model
        return ZStack(alignment: .topTrailing) {
            Color.clear
            if clean {
                // Faint inside the label: `.opacity` on the button itself left it deaf to taps (found by the crawler).
                Button { setClean(false) } label: {
                    Label("Show the tools and what was on the photo", systemImage: "viewfinder").opacity(0.5)
                }
                .controlButton(.overPhoto)
                .padding(8)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    if model.showHistogram {
                        HistogramView(data: model.histogram, clipHigh: $model.clipHigh, clipLow: $model.clipLow)
                    }
                    VStack(spacing: 8) {
                        Button("The photo alone: hide everything on it and the tools", systemImage: "viewfinder") { setClean(true) }
                            .controlButton(.overPhoto)
                        Button("Histogram", systemImage: "chart.bar") { model.showHistogram.toggle() }
                            .controlButton(.overPhoto, pressed: model.showHistogram)
                            .accessibilityAddTraits(model.showHistogram ? .isSelected : [])
                        Button("Loupe", systemImage: "magnifyingglass") { model.loupeOn.toggle() }
                            .controlButton(.overPhoto, pressed: model.loupeOn)
                            .accessibilityAddTraits(model.loupeOn ? .isSelected : [])
                            .disabled(!model.hasLoupe)
                            .accessibilityHint("The detail at full resolution; tap or drag on the photo to move it")
                        if model.canLook {
                            Button("Look around", systemImage: "rotate.3d") { model.lookAround(!model.looking) }
                                .controlButton(.overPhoto, pressed: model.looking)
                                .accessibilityAddTraits(model.looking ? .isSelected : [])
                                .accessibilityHint("The panorama from where it was taken: drag to look around")
                                .identified("photo.look")
                        }
                        Button("View", systemImage: "eye") { viewing = true }
                            .controlButton(.overPhoto, pressed: viewing)
                    }
                }
                .padding(8)
            }
        }
    }

    /// How far in, only while zoomed: a phone pinches back out, so it only reads the number (Tonalité's PhotoView,
    /// the owner's call there).
    @ViewBuilder private var zoomReadout: some View {
        GeometryReader { g in
            if let image = model.shownSize {
                let percent = model.viewport.percent(image: image, in: g.size, pixelsPerPoint: displayScale)
                if percent > 0 {
                    Text("\(percent) %")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.fg)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(Color.ground, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(12)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    @ViewBuilder private var placeholder: some View {
        if case .failed(let text) = model.phase {
            VStack(spacing: 12) {
                Text("Can’t open this photo").font(.headline).foregroundStyle(Color.fg)
                Text(text).font(.subheadline).foregroundStyle(Color.danger).multilineTextAlignment(.center)
                Button("Back to Tonalité") { model.closePhoto() }
                    .chip()
            }
            .padding(32)
            .frame(maxWidth: 420)
        }
    }

    /// What the photo is doing, as a chip at the middle of its bottom edge.
    @ViewBuilder private var activity: some View {
        let text: String? = switch model.phase {
        case .loading: "Opening the photo"
        case .saving: "Rendering at full size and saving"
        default: model.matching ? "Matching the camera" : nil
        }
        if let text {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini).tint(Color.fg)
                    Text(text).font(.caption).foregroundStyle(Color.fg)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .activityGround()
                // The first RAW opened with this build compiles its kernels (Decode's FirstOpenNote): said once.
                if model.phase == .loading && model.firstOpenNote {
                    Text(FirstOpenNote.text)
                        .font(.caption2).foregroundStyle(Color.fg2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .activityGround()
                        .frame(maxWidth: 320)
                        .identified("editor.firstOpenNote")
                }
            }
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 12)
            .transition(.opacity)
        }
    }

    // MARK: Tool strip

    private func strip(vertical: Bool) -> some View {
        ToolStrip(tool: $tool, toolsHidden: $toolsHidden, clean: $clean, vertical: vertical, onFilm: model.grading != nil)
    }
}

private extension View {
    /// The ground of what the photo is doing (`activity`): the photo shows faintly through it.
    func activityGround() -> some View {
        background(Color.ground.opacity(0.55), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
    }
}

/// Tonalité's split: the compared version left of a line, the edit right of it; the line is dragged to move it.
struct SplitLine: View {
    let model: EditorModel

    var body: some View {
        @Bindable var model = model
        GeometryReader { g in
            let x = g.size.width * model.splitAt
            ZStack(alignment: .top) {
                Rectangle().fill(Color.fg.opacity(0.8)).frame(width: 2)
                HStack(spacing: 0) {
                    Text(model.comparedName).fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.ground, in: RoundedRectangle(cornerRadius: Metrics.badgeRadius, style: .continuous))
                        .frame(width: 160, alignment: .trailing)
                        .padding(.trailing, 6)
                    Text("Edit").fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.ground, in: RoundedRectangle(cornerRadius: Metrics.badgeRadius, style: .continuous))
                        .frame(width: 160, alignment: .leading)
                        .padding(.leading, 6)
                }
                .font(.caption).foregroundStyle(Color.fg)
                .padding(.top, 8)
                .allowsHitTesting(false)
            }
            .frame(width: 44)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .position(x: x, y: g.size.height / 2)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("split")).onChanged { v in
                model.splitAt = min(max(v.location.x / max(g.size.width, 1), 0.02), 0.98)
            })
            .accessibilityElement()
            .accessibilityLabel("Split between \(model.comparedName.lowercased()) and the edit")
            .accessibilityValue("\(Int((model.splitAt * 100).rounded())) %")
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 0.05 : -0.05
                model.splitAt = min(max(model.splitAt + step, 0.02), 0.98)
            }
        }
        .coordinateSpace(.named("split"))
    }
}

/// The open group: its name, its tools as tabs, and the open tool's sliders.
///
/// The keyboard comes up over the sheet's foot (`covered`). If it hides the row being typed in, the sheet rises until
/// the row sits just above the keyboard, its top cut off where it would cover the photo for nothing: the photo and the
/// number being typed both stay in sight (the owner's note, 2026-12-10).
struct ToolSheet: View {
    let model: EditorModel
    @Binding var tool: Tool
    /// A column beside the photo (on its side), rather than a sheet under it.
    let side: Bool
    @Binding var share: Double
    let screenHeight: CGFloat
    /// How much of the sheet's foot the keyboard covers, in points.
    var covered: CGFloat = 0

    @State private var armed = false
    @State private var dragStart: Double?
    @State private var typing = TypingRow()
    private static let heights = [0.22, 0.30, 0.42]
    /// The sheet's own space, which its rise doesn't move: where a row being typed in is (`TypingRow`).
    nonisolated static let space = "sheet"

    /// How far the sheet rises, and how much of its top is cut off.
    struct Place: Equatable {
        var rise: CGFloat = 0
        var cut: CGFloat = 0
    }

    /// The row 8 points above the keyboard. The top is cut off down to 8 points over the row, so that the sheet covers
    /// no more of the photo than the row needs; never by more than the rise, so nothing under the photo is hidden.
    static func place(row: CGRect?, height: CGFloat, covered: CGFloat) -> Place {
        guard covered > 0, let row, !row.isNull else { return Place() }
        let rise = max(0, row.maxY + 8 - (height - covered))
        guard rise > 0 else { return Place() }
        return Place(rise: rise, cut: min(rise, max(0, row.minY - 8)))
    }

    var body: some View {
        GeometryReader { g in
            let place = Self.place(row: typing.frame, height: g.size.height, covered: covered)
            sheet
                .coordinateSpace(.named(Self.space))
                .environment(typing)
                .frame(width: g.size.width, height: g.size.height)
                // What is cut off is neither seen nor touched.
                .frame(height: max(0, g.size.height - place.cut), alignment: .bottom)
                .clipped()
                .contentShape(Rectangle())
                .offset(y: place.cut - place.rise)
                .animation(.smooth(duration: 0.25), value: place)
        }
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !side { handle }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    Text(tool.group.label).font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
                    if AppSettings.shared.hand == .right { Spacer(minLength: 0) }
                    if tool == .whiteBalance {
                        // Taller than the line it is on, and taking no more of it: the tabs stay where they are.
                        WhitePickButton(model: model).padding(.vertical, -8)
                    }
                }
                if offered.count > 1 { tabs }
            }
            .padding(.horizontal, 16)
            .padding(.top, side ? 8 : 0)
            .padding(.bottom, 8)
            let left = AppSettings.shared.hand == .left
            ZStack(alignment: left ? .leading : .trailing) {
                ScrollView(.vertical) {
                    ToolPanel(model: model, tool: tool)
                    // The panel's full width, whatever it holds: a panel of two chips (LUT with none chosen) was
                    // only as wide as they are, with the gutter drawn beside them in the middle of the sheet.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(left ? .trailing : .leading, 16)
                    .padding(left ? .leading : .trailing, 40)
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                // Each tool opens at its top, not where the last one was scrolled to.
                .id(tool)
                // The gutter: a swipe here scrolls the tools and never moves a slider.
                Capsule().fill(Color.line.opacity(0.7))
                    .frame(width: 2)
                    .padding(.vertical, 12)
                    .padding(left ? .leading : .trailing, 19)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.panel)
    }

    /// Tap steps the height small → medium → tall; press and hold, then drag, to set it.
    private var handle: some View {
        Capsule()
            .fill(armed ? Color.fg : Color.line)
            .frame(width: 40, height: 4)
            .frame(maxWidth: .infinity, minHeight: 24)
            .contentShape(Rectangle())
            .onTapGesture {
                let next = Self.heights.first { $0 > share + 0.01 } ?? Self.heights[0]
                withAnimation(.easeOut(duration: 0.2)) { share = next }
            }
            .gesture(
                LongPressGesture(minimumDuration: 0.25)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                    .onChanged { value in
                        guard case .second(true, let drag) = value else { return }
                        armed = true
                        guard let drag else { return }
                        let start = dragStart ?? share
                        dragStart = start
                        share = min(max(start - drag.translation.height / max(screenHeight, 1), 0.18), 0.6)
                    }
                    .onEnded { _ in
                        armed = false
                        dragStart = nil
                    })
            .sensoryFeedback(.impact(weight: .light), trigger: armed)
            .accessibilityElement()
            .accessibilityLabel("Panel height")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Tap to change it, or press and hold, then drag")
    }

    /// The group's tools, in a row that only scrolls if it can't fit (a large text size), and then starts at the left
    /// for each group.
    private var tabs: some View {
        ViewThatFits(in: .horizontal) {
            tabRow
            ScrollView(.horizontal) { tabRow }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .edgeShade(.horizontal, over: Color.panel)
                .id(tool.group)
        }
    }

    /// The group's tools, on a photo or on a film's frame.
    private var offered: [Tool] { tool.group.tools(onFilm: model.grading != nil) }

    private var tabRow: some View {
        HStack(spacing: 4) {
            ForEach(offered) { t in
                let on = t == tool
                Button { tool = t } label: {
                    Text(t.label)
                        .font(.subheadline)
                        .foregroundStyle(on ? Color.fg : Color.fg2)
                        .padding(.horizontal, 12)
                        .frame(height: Metrics.control)
                        .background {
                            RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                                .fill(on ? Color.pickGround : Color.clear)
                                .strokeBorder(on ? Color.pick : Color.clear, lineWidth: 1)
                        }
                        // Drawn at the control height, answering to 44 points (the style guide's "Size").
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -4)
                .accessibilityAddTraits(on ? .isSelected : [])
                .identified("tab.\(t.rawValue)")
            }
        }
    }
}

/// The row of the field being typed in, if it is in the sheet, in the sheet's own space (`ToolSheet.space`).
@MainActor @Observable final class TypingRow {
    private(set) var frame: CGRect?
    @ObservationIgnored private var owner: UUID?

    func show(_ id: UUID, _ frame: CGRect) {
        owner = id
        self.frame = frame
    }

    func hide(_ id: UUID) {
        guard owner == id else { return }
        owner = nil
        frame = nil
    }
}

extension View {
    /// This is the row of a field, typed in while `typing`: in the sheet, it is kept above the keyboard.
    func typingRow(_ typing: Bool) -> some View { modifier(TypingRowMark(typing: typing)) }
}

private struct TypingRowMark: ViewModifier {
    let typing: Bool
    @Environment(TypingRow.self) private var row: TypingRow?
    @State private var id = UUID()
    @State private var frame = CGRect.null

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ToolSheet.space)) } action: { f in
                frame = f
                if typing { row?.show(id, f) }
            }
            .onChange(of: typing, initial: true) { _, on in
                if on { row?.show(id, frame) } else { row?.hide(id) }
            }
            .onDisappear { row?.hide(id) }
    }
}

/// The tool strip: one entry per group; tapping the open group's hides its sheet. Upright, the row sits against the
/// hand's edge; on its side, the column is at the hand's edge (`ContentView.editor`).
struct ToolStrip: View {
    @Binding var tool: Tool
    @Binding var toolsHidden: Bool
    @Binding var clean: Bool
    let vertical: Bool
    /// A film's frame is graded: only what its grade draws (`Tool.onFilm`).
    let onFilm: Bool

    var body: some View {
        let current = toolsHidden || clean ? nil : tool.group
        let items = ForEach(ToolGroup.allCases.filter { !$0.tools(onFilm: onFilm).isEmpty }) { g in
            let on = current == g
            Button {
                if on {
                    toolsHidden = true
                } else {
                    if tool.group != g { tool = g.opens(onFilm: onFilm) }
                    toolsHidden = false
                    clean = false
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: g.symbol)
                        .accessibilityHidden(true)
                        .font(.system(size: 22))
                        .frame(width: 48, height: 32)
                        .background {
                            let shape = RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                            if on { shape.fill(Color.pickGround).strokeBorder(Color.pick, lineWidth: 1) }
                        }
                    Text(g.label).font(.system(size: 13)).lineLimit(1)
                }
                .foregroundStyle(on ? Color.fg : Color.fg2)
                .frame(width: Metrics.stripItem, height: Metrics.strip)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
            .identified("group.\(g.rawValue)")
        }
        return Group {
            if vertical {
                ScrollView(.vertical) { VStack(spacing: 0) { items } }
                    .edgeShade(.vertical, over: Color.strip)
                    .frame(width: Metrics.stripItem)
                    .background(Color.strip.ignoresSafeArea())
            } else {
                // Against the hand's edge (Settings → Hand), where the thumb is: the owner's note, 2026-12-09. Only
                // a row that fits moves; a longer one scrolls from its first group, as the web's nine do.
                ScrollView(.horizontal) { HStack(spacing: 0) { items } }
                    .defaultScrollAnchor(AppSettings.shared.hand == .left ? .leading : .trailing, for: .alignment)
                    .edgeShade(.horizontal, over: Color.strip)
                    .frame(height: Metrics.strip)
                    .background(Color.strip.ignoresSafeArea(edges: .bottom))
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}

extension View {
    /// Shades the end of a scrolled row (or column) behind which more of it lies, so a cut-off item reads as "more
    /// this way": the owner's note, 2026-12-16, on the tool strip. An end with nothing beyond it stays clear.
    func edgeShade(_ axis: Axis, over ground: Color) -> some View { modifier(EdgeShade(axis: axis, ground: ground)) }
}

private struct EdgeShade: ViewModifier {
    let axis: Axis
    let ground: Color
    @State private var before = false
    @State private var after = false

    private static let depth: CGFloat = 44

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: [Bool].self) { g in
                let seen = g.visibleRect
                return axis == .horizontal
                    ? [seen.minX > 1, seen.maxX < g.contentSize.width - 1]
                    : [seen.minY > 1, seen.maxY < g.contentSize.height - 1]
            } action: { _, ends in
                withAnimation(.easeOut(duration: 0.15)) {
                    before = ends[0]
                    after = ends[1]
                }
            }
            .overlay(alignment: axis == .horizontal ? .leading : .top) { shade(before, from: axis == .horizontal ? .leading : .top) }
            .overlay(alignment: axis == .horizontal ? .trailing : .bottom) { shade(after, from: axis == .horizontal ? .trailing : .bottom) }
    }

    /// A shadow at the edge, darker than the ground, so it shows even where no item is cut: the items beyond fade into
    /// it, and the ground darkens toward the edge.
    private func shade(_ on: Bool, from edge: UnitPoint) -> some View {
        LinearGradient(
            stops: [.init(color: Color.black.opacity(0.55), location: 0), .init(color: ground.opacity(0.5), location: 0.5),
                    .init(color: ground.opacity(0), location: 1)],
            startPoint: edge, endPoint: UnitPoint(x: 1 - edge.x, y: 1 - edge.y))
            .frame(width: axis == .horizontal ? Self.depth : nil, height: axis == .vertical ? Self.depth : nil)
            .opacity(on ? 1 : 0)
            // The strip's own height: not down under the home indicator, where its ground goes on (the owner,
            // 2026-12-19: "the shading going to the bottom of the app instead of just the edges of the toolbar").
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
