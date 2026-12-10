import SwiftUI
import UIKit
import SwiftData
import PhotosUI

// MARK: - Model (kept in memory while the app is open)

/// What a sticker shows: the photo crop, or the vector letter in its colour.
enum StickerArt {
    case image(UIImage)
    case cutout(UIImage)   // EXPERIMENT (cutout): the crop cut along its vector, no border
    case vector(VectorShape, Color)

    /// width / height
    var aspect: CGFloat {
        switch self {
        case .image(let img), .cutout(let img): return img.size.height > 0 ? img.size.width / img.size.height : 1
        case .vector(let shape, _): return shape.height > 0 ? CGFloat(shape.width / shape.height) : 1
        }
    }
}

/// One letter placed on the canvas. Position and size are relative to the canvas,
/// so it looks the same on screen and in the exported image.
struct Sticker: Identifiable {
    let id = UUID()
    let glyphID: PersistentIdentifier
    let isCrop: Bool
    let art: StickerArt
    var center: CGPoint          // 0–1 of the canvas width / height
    var scale: CGFloat = 1       // 1 = a quarter of the canvas width tall
    var angle: Angle = .zero
    var z: Double = 0            // higher = on top

    func size(in canvas: CGSize) -> CGSize {
        let h = canvas.width * 0.25 * scale
        return CGSize(width: h * art.aspect, height: h)
    }
}

enum MakeBackground: String, CaseIterable {
    case board = "Whiteboard"
    case photo = "Photo"
}

enum StickerSource: String, CaseIterable {
    case letters = "Letters"        // vectors
    case crops = "Crops"            // cut from the photos
    case background = "Background"  // what the canvas sits on
}

// MARK: - Make tab

/// Make: a sticker editor. Pick a whiteboard or a photo, tap letters below to add them,
/// drag / pinch / twist them, then export. A whiteboard exports with no background by default.
struct MakeView: View {
    @Query(sort: \Glyph.createdAt, order: .reverse) private var glyphs: [Glyph]
    @Query(sort: \SourcePhoto.createdAt, order: .reverse) private var photos: [SourcePhoto]
    @State private var backgroundPhotoID: PersistentIdentifier?   // which collected photo is the background
    @State private var libraryItem: PhotosPickerItem?

    @State private var stickers: [Sticker] = []
    @State private var selected: UUID?
    @State private var background: MakeBackground = .board
    @State private var photo: UIImage?
    @State private var source: StickerSource = .letters
    @State private var exporting = false
    @State private var confirmClear = false
    @State private var canvasSize: CGSize = .zero
    @State private var panelOpen = false          // the letters panel pulled up
    @State private var letterFilter: String?      // nil = all, otherwise "A", "B"… (same shelves as the Shelf)
    @State private var feedback: String?          // "saved to photos" / "shared", shown in the middle for a moment
    @State private var panelDrag: CGFloat = 0     // how far the finger has moved the panel (up = negative)

    private let panelClosed: CGFloat = 160        // panel height when down; the canvas never changes size

    private var vectorGlyphs: [Glyph] { glyphs.filter { $0.vectorData != nil } }
    private var sourceGlyphs: [Glyph] {
        switch source {
        case .letters: return vectorGlyphs
        case .crops: return glyphs
        case .background: return []
        }
    }
    /// The shelves (A, B, … 0–9, #) that have something in the current tab, in Shelf order.
    private var availableShelves: [String] {
        let have = Set(sourceGlyphs.map(\.shelf))
        return Self.shelfOrder.filter { have.contains($0) }
    }
    private static let shelfOrder = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init) + ["0–9", "#"]
    private var stripGlyphs: [Glyph] {
        guard let letterFilter else { return sourceGlyphs }
        return sourceGlyphs.filter { $0.shelf == letterFilter }
    }

    /// The canvas is always 3:4, whatever the tab or background (a photo fills it), so it never jumps.
    private let canvasAspect: CGFloat = 0.75

    var body: some View {
        GeometryReader { geo in
            let openHeight = max(panelClosed, geo.size.height * 0.6)
            let height = min(max(panelClosed, (panelOpen ? openHeight : panelClosed) - panelDrag), openHeight)
            VStack(spacing: 14) {
                header
                    .padding(.horizontal, 16)
                canvasArea
                    .padding(.horizontal, 16)
                Color.clear.frame(height: panelClosed + 2)    // room for the closed panel, plus a 16 pt gap
            }
            .padding(.top, 8)
            .overlay(alignment: .bottom) {
                panel(height: height, openHeight: openHeight)
            }
        }
        .background { MistBackground() }
        .overlay {
            if let feedback {
                CenterHUD(text: feedback)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: feedback)
        .safeAreaInset(edge: .bottom) { MistTabBar(fade: false) }
        .confirmationDialog("Clear the canvas?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { clearCanvas() }
        }
        .sheet(isPresented: $exporting) {
            MakeExportSheet(stickers: stickers, background: background, photo: photo, canvasSize: canvasSize) { message in
                exporting = false
                showFeedback(message)
            }
                .presentationDetents([.large])
                .presentationBackground(Mist.paper)
                .presentationCornerRadius(28)
        }
    }

    // MARK: Top

    private var header: some View {
        ZStack {
            PageHeader(title: "make")
            HStack {
                GlassIconButton(systemImage: "trash", label: "Clear canvas") { confirmClear = true }
                    .disabled(stickers.isEmpty)
                    .opacity(stickers.isEmpty ? 0.4 : 1)
                Spacer()
                Button {
                    selected = nil
                    exporting = true
                } label: {
                    DoodleLabel("export", icon: "square.and.arrow.up", size: 18)
                        .font(.ui(14, .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .background(Mist.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(stickers.isEmpty)
                .opacity(stickers.isEmpty ? 0.4 : 1)
            }
        }
    }

    // MARK: Canvas

    private var canvasArea: some View {
        GeometryReader { geo in
            // room for the 7 pt paper border
            let size = fit(aspect: canvasAspect, in: CGSize(width: geo.size.width - 14, height: geo.size.height - 14))
            ZStack {
                CanvasBackdrop(background: background, photo: photo, editing: true)
                    .contentShape(Rectangle())
                    .onTapGesture { selected = nil }

                ForEach($stickers) { $sticker in
                    EditableSticker(sticker: $sticker,
                                    canvas: size,
                                    selected: selected == sticker.id,
                                    onSelect: { select(sticker.id) },
                                    onDelete: { remove(sticker.id) },
                                    onDuplicate: { duplicate(sticker.id) })
                        .zIndex(sticker.z)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .coordinateSpace(name: "makeCanvas")
            .padding(7)
            .background(Mist.card)
            .shadow(color: Mist.shadow.opacity(0.22), radius: 6, y: 3)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
            .onAppear { canvasSize = size }
            .onChange(of: size) { _, new in canvasSize = new }
        }
    }

    private func fit(aspect: CGFloat, in box: CGSize) -> CGSize {
        guard box.width > 0, box.height > 0 else { return .zero }
        if box.width / box.height > aspect {
            return CGSize(width: box.height * aspect, height: box.height)
        }
        return CGSize(width: box.width, height: box.width / aspect)
    }

    // MARK: Letters panel (pull up to see more, like Xingtu's sticker drawer)

    private func panel(height: CGFloat, openHeight: CGFloat) -> some View {
        VStack(spacing: 8) {
            // grabber + tabs: drag up / down here, or tap the grabber
            VStack(spacing: 8) {
                Capsule()
                    .fill(Mist.ink.opacity(0.22))
                    .frame(width: 38, height: 5)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.snappy) { panelOpen.toggle() } }
                    .accessibilityLabel(panelOpen ? "Lower the letters panel" : "Raise the letters panel")
                sourceTabs
            }
            .contentShape(Rectangle())
            .gesture(
                // measured on the screen, not inside the panel: the panel itself moves while you drag,
                // and measuring inside it made the drag fight itself (the "twitching")
                // the drag is kept in @State (not @GestureState): @GestureState snaps back to 0 the moment
                // the finger lifts, before the panel settles, which made it jump down and spring up again
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { v in panelDrag = v.translation.height }
                    .onEnded { v in
                        let base = panelOpen ? openHeight : panelClosed
                        let landing = base - v.predictedEndTranslation.height
                        withAnimation(.smooth(duration: 0.3)) {
                            panelOpen = landing > (panelClosed + openHeight) / 2
                            panelDrag = 0
                        }
                    }
            )

            if source == .background {
                ScrollView { backgroundGrid.padding(.bottom, 12) }
                    .scrollIndicators(.hidden)
            } else {
                // all · a · b · c tabs show once the panel is pulled up
                if panelOpen { letterTabs }
                let items = stripGlyphs
                if items.isEmpty {
                    Text(source == .letters ? "No vectors yet" : "No letters yet")
                        .font(.ui(14))
                        .foregroundStyle(Mist.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 12) {
                            ForEach(items) { g in
                                Button { add(g) } label: {
                                    PanelTile(glyph: g, crop: source == .crops, count: count(of: g))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Add \(g.character)")
                            }
                        }
                        .padding(.top, 6)
                        .padding(.bottom, 16)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .padding(.horizontal, 24)
        .frame(height: height, alignment: .top)
        .transaction { if panelDrag != 0 { $0.animation = nil } }   // follow the finger exactly while dragging
        .frame(maxWidth: .infinity)
        // no box: the page colour with a faint line on top; nothing scrolls under the tab bar
        .background(Mist.paper)
        .overlay(alignment: .top) { Rectangle().fill(Mist.ink.opacity(0.10)).frame(height: 1) }
        .clipped()
        .onChange(of: source) { _, _ in letterFilter = nil }
        .onChange(of: panelOpen) { _, open in if !open { letterFilter = nil } }
    }

    /// letters · crops · background as plain hand-written words; the chosen one is darker and underlined.
    private var sourceTabs: some View {
        HStack(alignment: .top, spacing: 26) {
            ForEach(StickerSource.allCases, id: \.self) { option in
                let on = option == source
                Button {
                    withAnimation(.snappy(duration: 0.2)) { source = option }
                } label: {
                    VStack(spacing: 0) {
                        Text(option.rawValue)
                            .font(.serif(on ? 26 : 24))
                            .foregroundStyle(Mist.ink.opacity(on ? 1 : 0.45))
                        HandUnderline()
                            .stroke(on ? Mist.ink : .clear, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                            .frame(width: 54, height: 7)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// all · a · b · c … (only letters you have in this tab). The chosen one is underlined.
    private var letterTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                UnderlineTab(title: "All", on: letterFilter == nil) { letterFilter = nil }
                ForEach(availableShelves, id: \.self) { key in
                    UnderlineTab(title: key, on: letterFilter == key) { letterFilter = key }
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 30)
    }

    /// Blank paper, a photo from the library, or any collected photo.
    private var backgroundGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 12) {
            Button {
                background = .board
                backgroundPhotoID = nil
            } label: {
                backgroundTile("Blank", on: background == .board) {
                    CanvasBackdrop(background: .board, photo: nil, editing: true)
                }
            }
            .buttonStyle(.plain)

            PhotosPicker(selection: $libraryItem, matching: .images) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Mist.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: 50, height: 60)
                    .overlay { Doodle("plus", size: 23).foregroundStyle(Mist.ink) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose from photos")

            ForEach(photos) { p in
                Button { useBackground(p) } label: {
                    backgroundTile(p.placeName ?? p.createdAt.formatted(.dateTime.month().day()),
                                   on: background == .photo && backgroundPhotoID == p.persistentModelID) {
                        StoredPhotoImage(data: p.imageData, maxPixel: 200)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 6)
        .onChange(of: libraryItem) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else { return }
                let img = await Task.detached(priority: .userInitiated) { PhotoTools.thumbnail(data, maxPixel: 2048) }.value
                if let img {
                    photo = img
                    background = .photo
                    backgroundPhotoID = nil
                }
                libraryItem = nil
            }
        }
    }

    private func backgroundTile<Content: View>(_ title: String, on: Bool, @ViewBuilder content: () -> Content) -> some View {
        Color.clear
            .frame(width: 50, height: 60)
            .overlay { content() }
            .cutCard(border: 3)
            .overlay {
                if on { RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Mist.ink, lineWidth: 2).padding(-3) }
            }
            .accessibilityLabel(title)
    }

    private func useBackground(_ p: SourcePhoto) {
        let data = p.imageData, id = p.persistentModelID
        Task {
            let img = await Task.detached(priority: .userInitiated) { PhotoTools.thumbnail(data, maxPixel: 2048) }.value
            guard let img else { return }
            photo = img
            background = .photo
            backgroundPhotoID = id
        }
    }

    private func count(of g: Glyph) -> Int {
        let crop = source == .crops
        return stickers.filter { $0.glyphID == g.persistentModelID && $0.isCrop == crop }.count
    }

    // MARK: Actions

    private var topZ: Double { (stickers.map(\.z).max() ?? 0) + 1 }

    private func add(_ g: Glyph) {
        let crop = source == .crops
        let art: StickerArt
        if crop {
            // EXPERIMENT (cutout): use the letter cut out along its vector when there is one
            if let cut = Cutout.image(for: g) {
                art = .cutout(cut)
            } else {
                guard let img = UIImage(data: g.imageData) else { return }
                art = .image(img)
            }
        } else {
            guard let v = g.vector, v.shape.width > 0, v.shape.height > 0 else { return }
            art = .vector(v.shape, Color(hex: v.colorHex))
        }
        // new letters land near the middle, nudged so they don't stack exactly
        let n = stickers.count
        let dx = CGFloat(n % 5 - 2) * 0.07
        let dy = CGFloat((n / 5) % 4) * 0.07 - 0.1
        let s = Sticker(glyphID: g.persistentModelID, isCrop: crop, art: art,
                        center: CGPoint(x: 0.5 + dx, y: 0.5 + dy), z: topZ)
        withAnimation(.snappy(duration: 0.2)) { stickers.append(s) }
        selected = s.id
    }

    /// Show the saved / shared message in the middle of the screen, then hide it.
    private func showFeedback(_ text: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))   // let the export sheet slide away first
            feedback = text
            try? await Task.sleep(for: .seconds(1.6))
            if feedback == text { feedback = nil }
        }
    }

    /// Take every sticker off the canvas (the background stays).
    private func clearCanvas() {
        withAnimation(.snappy(duration: 0.2)) { stickers.removeAll() }
        selected = nil
    }

    private func select(_ id: UUID) {
        guard let i = stickers.firstIndex(where: { $0.id == id }) else { return }
        if stickers[i].z < topZ - 1 { stickers[i].z = topZ }   // bring to front
        selected = id
    }

    private func remove(_ id: UUID) {
        withAnimation(.snappy(duration: 0.2)) { stickers.removeAll { $0.id == id } }
        selected = nil
    }

    private func duplicate(_ id: UUID) {
        guard let s = stickers.first(where: { $0.id == id }) else { return }
        var copy = Sticker(glyphID: s.glyphID, isCrop: s.isCrop, art: s.art,
                           center: CGPoint(x: min(s.center.x + 0.06, 0.95), y: min(s.center.y + 0.06, 0.95)),
                           scale: s.scale, angle: s.angle)
        copy.z = topZ
        stickers.append(copy)
        selected = copy.id
    }
}

// MARK: - Canvas pieces

/// Whiteboard (white, faint dots while editing) or the chosen photo.
struct CanvasBackdrop: View {
    let background: MakeBackground
    let photo: UIImage?
    var editing = false

    var body: some View {
        if background == .photo, let photo {
            Color.clear
                .overlay {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
        } else {
            ZStack {
                Mist.card
                if editing {
                    Canvas { ctx, size in
                        let step: CGFloat = 18
                        var y = step / 2
                        while y < size.height {
                            var x = step / 2
                            while x < size.width {
                                ctx.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)),
                                         with: .color(Mist.ink.opacity(0.12)))
                                x += step
                            }
                            y += step
                        }
                    }
                }
            }
        }
    }
}

/// The picture of one sticker, filling its frame.
struct StickerArtView: View {
    let art: StickerArt

    var body: some View {
        switch art {
        case .image(let img):
            // a cut-out card: the crop with an off-white border
            Image(uiImage: img)
                .resizable()
                .padding(3)
                .background(Mist.card)
                .shadow(color: .black.opacity(0.22), radius: 2.5, y: 1.5)
        case .cutout(let img):   // EXPERIMENT (cutout): just the letter, transparent around it
            Image(uiImage: img)
                .resizable()
        case .vector(let shape, let color):
            // a die-cut sticker: the letter with an off-white outline (no shadow)
            ZStack {
                VectorLetterShape(shape: shape)
                    .stroke(Mist.card, style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                VectorLetterShape(shape: shape)
                    .fill(color, style: FillStyle(eoFill: true))
            }
            .padding(4)
        }
    }
}

/// A sticker you can move (drag), resize (pinch or the corner knob) and turn (two fingers
/// or the corner knob). Selected: dashed frame, × to delete, + to duplicate.
struct EditableSticker: View {
    @Binding var sticker: Sticker
    let canvas: CGSize
    let selected: Bool
    var onSelect: () -> Void
    var onDelete: () -> Void
    var onDuplicate: () -> Void

    @GestureState private var drag: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var twist: Angle = .zero
    @State private var knobStart: (scale: CGFloat, angle: Angle, vector: CGVector)?

    private static let minScale: CGFloat = 0.25
    private static let maxScale: CGFloat = 5

    var body: some View {
        let base = sticker.size(in: canvas)
        let size = CGSize(width: base.width * pinch, height: base.height * pinch)
        let center = CGPoint(x: sticker.center.x * canvas.width, y: sticker.center.y * canvas.height)

        StickerArtView(art: sticker.art)
            .frame(width: max(size.width, 1), height: max(size.height, 1))
            .contentShape(Rectangle())   // grab anywhere in the box, not just the ink
            .overlay {
                if selected {
                    Rectangle()
                        .stroke(Mist.ink, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .padding(-6)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                if selected {
                    knob("xmark", label: "Delete") { onDelete() }
                        .offset(x: -19, y: -19)
                }
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    knob("plus", label: "Duplicate") { onDuplicate() }
                        .offset(x: 19, y: -19)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if selected {
                    resizeKnob(center: center)
                        .offset(x: 19, y: 19)
                }
            }
            .rotationEffect(sticker.angle + twist)
            .onTapGesture { onSelect() }
            .gesture(moveGesture.simultaneously(with: pinchGesture.simultaneously(with: twistGesture)))
            .position(x: center.x + drag.width, y: center.y + drag.height)
    }

    // MARK: Gestures

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("makeCanvas"))
            .updating($drag) { value, state, _ in state = value.translation }
            .onChanged { _ in if !selected { onSelect() } }
            .onEnded { value in
                guard canvas.width > 0, canvas.height > 0 else { return }
                sticker.center.x = min(max(sticker.center.x + value.translation.width / canvas.width, 0), 1)
                sticker.center.y = min(max(sticker.center.y + value.translation.height / canvas.height, 0), 1)
            }
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { value in
                sticker.scale = min(max(sticker.scale * value.magnification, Self.minScale), Self.maxScale)
            }
    }

    private var twistGesture: some Gesture {
        RotateGesture()
            .updating($twist) { value, state, _ in state = value.rotation }
            .onEnded { value in sticker.angle += value.rotation }
    }

    // MARK: Knobs

    private func knob(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Doodle(icon, size: 16)
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Mist.ink, in: Circle())
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                .frame(width: 38, height: 38)   // bigger touch area
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Drag the corner: away from the middle = bigger, around it = turn.
    private func resizeKnob(center: CGPoint) -> some View {
        Doodle("arrow.up.left.and.arrow.down.right", size: 14)
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(Mist.ink, in: Circle())
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .frame(width: 38, height: 38)
            .contentShape(Circle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("makeCanvas"))
                    .onChanged { value in
                        if knobStart == nil {
                            let v = CGVector(dx: value.startLocation.x - center.x, dy: value.startLocation.y - center.y)
                            knobStart = (sticker.scale, sticker.angle, v)
                        }
                        guard let start = knobStart else { return }
                        let now = CGVector(dx: value.location.x - center.x, dy: value.location.y - center.y)
                        let d0 = max(hypot(start.vector.dx, start.vector.dy), 1)
                        let d1 = hypot(now.dx, now.dy)
                        sticker.scale = min(max(start.scale * d1 / d0, Self.minScale), Self.maxScale)
                        let a0 = atan2(start.vector.dy, start.vector.dx)
                        let a1 = atan2(now.dy, now.dx)
                        sticker.angle = start.angle + .radians(Double(a1 - a0))
                    }
                    .onEnded { _ in knobStart = nil }
            )
            .accessibilityLabel("Resize and turn")
    }
}

/// One letter in the strip under the canvas.
struct StripTile: View {
    let glyph: Glyph
    let crop: Bool
    var count = 0

    var body: some View {
        Group {
            if crop {
                Color.clear
                    .frame(width: 54, height: 66)
                    .overlay { GlyphArt(glyph: glyph, fill: true) }
                    .cutCard(border: 3, tilt: cardTilt(glyph.character, max: 1.5))
            } else {
                GlyphArt(glyph: glyph, preferVector: true)
                    .padding(10)
                    .frame(width: 60, height: 72)
                    .background(Mist.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: Mist.shadow.opacity(0.15), radius: 2, y: 1)
            }
        }
        .frame(width: 60, height: 72)
        .overlay(alignment: .topTrailing) {
            if count > 0 {
                Text("\(count)")
                    .font(.ui(11, .bold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Mist.ink, in: Capsule())
                    .offset(x: 5, y: -5)
            }
        }
    }
}

/// A letter in the pull-up panel: just the rounded crop (or the vector on pale paper), no frame.
struct PanelTile: View {
    let glyph: Glyph
    let crop: Bool
    var count = 0

    var body: some View {
        Color.clear
            .aspectRatio(0.82, contentMode: .fit)
            .overlay {
                if crop, let cut = Cutout.image(for: glyph) {   // EXPERIMENT (cutout)
                    Image(uiImage: cut)
                        .resizable()
                        .scaledToFit()
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if crop {
                    GlyphArt(glyph: glyph, fill: true)
                } else {
                    GlyphArt(glyph: glyph, preferVector: true)
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if count > 0 {
                    Text("\(count)")
                        .font(.ui(11, .bold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Mist.ink, in: Capsule())
                        .offset(x: 5, y: -5)
                }
            }
    }
}

// MARK: - Background photo picker

/// Pick one of your collected photos, or any photo from the library.
struct BackgroundPhotoSheet: View {
    var onPick: (UIImage) -> Void

    @Query(sort: \SourcePhoto.createdAt, order: .reverse) private var photos: [SourcePhoto]
    @Environment(\.dismiss) private var dismiss
    @State private var libraryItem: PhotosPickerItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Background")
                        .font(.serif(26))
                        .foregroundStyle(Mist.ink)
                    Spacer()
                    PhotosPicker(selection: $libraryItem, matching: .images) {
                        DoodleLabel("Library", icon: "photo.on.rectangle", size: 18)
                            .font(.ui(14, .semibold))
                            .foregroundStyle(Mist.ink)
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .glass(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                if !photos.isEmpty {
                    Text("Your photos")
                        .font(.ui(12, .semibold))
                        .foregroundStyle(Mist.muted)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(photos) { p in
                            Button { pick(p.imageData) } label: {
                                Color.clear
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay { StoredPhotoImage(data: p.imageData, maxPixel: 400) }
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(20)
        }
        .onChange(of: libraryItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { pick(data) }
            }
        }
    }

    private func pick(_ data: Data) {
        Task {
            let img = await Task.detached(priority: .userInitiated) { PhotoTools.thumbnail(data, maxPixel: 2048) }.value
            guard let img else { return }
            onPick(img)
            dismiss()
        }
    }
}

// MARK: - Export

/// The finished picture: same layout as the canvas, without dots or selection frames.
struct ExportCanvas: View {
    let stickers: [Sticker]
    let size: CGSize
    let fill: Fill

    enum Fill { case none, white, photo(UIImage) }

    var body: some View {
        ZStack {
            switch fill {
            case .none: Color.clear
            case .white: Color.white
            case .photo(let img): CanvasBackdrop(background: .photo, photo: img)
            }
            ForEach(stickers.sorted { $0.z < $1.z }) { s in
                let sz = s.size(in: size)
                StickerArtView(art: s.art)
                    .frame(width: sz.width, height: sz.height)
                    .rotationEffect(s.angle)
                    .position(x: s.center.x * size.width, y: s.center.y * size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

/// Choose how to export, preview it, then save or share the PNG.
/// Whiteboard: no background by default. Photo: with the photo by default.
struct MakeExportSheet: View {
    let stickers: [Sticker]
    let background: MakeBackground
    let photo: UIImage?
    let canvasSize: CGSize
    var onFinished: (String) -> Void = { _ in }   // called after saving or sharing, with the message to show

    enum Choice: Hashable { case clear, white, photo }

    struct Option: Identifiable {
        let id: Choice
        let title: String
        let detail: String
    }

    @State private var choice: Choice
    @State private var png: Data?
    @State private var preview: UIImage?

    init(stickers: [Sticker], background: MakeBackground, photo: UIImage?, canvasSize: CGSize,
         onFinished: @escaping (String) -> Void = { _ in }) {
        self.stickers = stickers
        self.background = background
        self.photo = photo
        self.canvasSize = canvasSize
        self.onFinished = onFinished
        _choice = State(initialValue: background == .photo && photo != nil ? .photo : .clear)
    }

    private var options: [Option] {
        if background == .photo && photo != nil {
            return [Option(id: .photo, title: "With photo", detail: "Letters on your photo"),
                    Option(id: .clear, title: "Letters only", detail: "Transparent PNG, photo removed")]
        }
        return [Option(id: .clear, title: "No background", detail: "Transparent PNG, letters only"),
                Option(id: .white, title: "White background", detail: "Letters on white")]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Export")
                    .font(.serif(28))
                    .foregroundStyle(Mist.ink)

                // preview (a checkerboard shows where it's transparent)
                ZStack {
                    if choice == .clear { Checkerboard() }
                    if let preview {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFit()
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                VStack(spacing: 8) {
                    ForEach(options) { option in
                        optionRow(option)
                    }
                }

                Button("Save or share") {
                    guard let png, let image = UIImage(data: png) else { return }
                    ShareSheet.present([image]) { type, completed in
                        guard completed else { return }   // cancelled: no message
                        switch type {
                        case .some(.saveToCameraRoll): onFinished("Saved to photos")
                        case .some(.copyToPasteboard): onFinished("Copied")
                        default: onFinished("Shared")
                        }
                    }
                }
                .buttonStyle(.mist)
                .disabled(png == nil)
            }
            .padding(20)
        }
        .task(id: choice) { render() }
    }

    private func optionRow(_ option: Option) -> some View {
        let on = option.id == choice
        return Button {
            choice = option.id
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title)
                        .font(.ui(15, .semibold))
                    Text(option.detail)
                        .font(.ui(12))
                        .foregroundStyle(Mist.muted)
                }
                Spacer()
                Image(systemName: on ? "largecircle.fill.circle" : "circle")
                    .font(.ui(20))
            }
            .foregroundStyle(Mist.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Mist.card.opacity(on ? 1 : 0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(on ? Mist.ink : Mist.ink.opacity(0.12), lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @MainActor
    private func render() {
        let size = canvasSize.width > 0 ? canvasSize : CGSize(width: 360, height: 480)
        let fill: ExportCanvas.Fill
        switch choice {
        case .clear: fill = .none
        case .white: fill = .white
        case .photo: fill = photo.map { .photo($0) } ?? .white
        }
        let renderer = ImageRenderer(content: ExportCanvas(stickers: stickers, size: size, fill: fill))
        renderer.scale = 3
        renderer.isOpaque = choice != .clear
        let image = renderer.uiImage
        preview = image
        png = image?.pngData()
    }
}

/// Grey-and-white squares, the usual sign for "transparent".
struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 12
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            var y: CGFloat = 0, row = 0
            while y < size.height {
                var x: CGFloat = row % 2 == 0 ? 0 : s
                while x < size.width {
                    ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(Color(white: 0.9)))
                    x += s * 2
                }
                y += s
                row += 1
            }
        }
    }
}

#Preview {
    MakeView()
        .environment(AppRouter())
        .modelContainer(for: [Glyph.self, SourcePhoto.self], inMemory: true)
}

// MARK: - Feedback

/// A pale tile in the middle of the screen: a check and a short message.
struct CenterHUD: View {
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            Doodle("checkmark", size: 39)
            Text(text)
                .font(.ui(14, .medium))
        }
        .foregroundStyle(Mist.ink)
        .frame(width: 164, height: 132)
        .glass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

/// The system share sheet (Save Image, AirDrop, Messages…), telling us what was picked.
enum ShareSheet {
    static func present(_ items: [Any], completion: @escaping (UIActivity.ActivityType?, Bool) -> Void) {
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.completionWithItemsHandler = { type, completed, _, _ in
            DispatchQueue.main.async { completion(type, completed) }
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = scene.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        sheet.popoverPresentationController?.sourceView = top.view
        top.present(sheet, animated: true)
    }
}
