import SwiftUI
import SwiftData
import UniformTypeIdentifiers

// MARK: - Guided flow: one letter after another

/// Walks through letters one by one (after collecting a photo, or "Make vectors" on a photo page).
/// Skip or Next moves on; at the end there's a short "done" page.
struct VectorQueueView: View {
    let ids: [PersistentIdentifier]
    var onFinish: (() -> Void)? = nil   // nil = just go back

    @State private var index = 0
    @State private var savedCount = 0
    @State private var savedIDs: [PersistentIdentifier] = []
    @Environment(AppRouter.self) private var router
    @State private var toast: String?
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if index < ids.count, let glyph = modelContext.model(for: ids[index]) as? Glyph {
                VectorEditorView(glyph: glyph,
                                 progress: "Letter \(index + 1) of \(ids.count)",
                                 saveLabel: index == ids.count - 1 ? "Done" : "Next",
                                 onSkip: { index += 1 },
                                 onSaved: {
                                     savedCount += 1
                                     savedIDs.append(ids[index])
                                     flash("“\(glyph.character)” saved")
                                     index += 1
                                 })
                    .id(ids[index])   // a fresh editor for every letter
            } else {
                doneView
            }
        }
        .modifier(ToastOverlay(text: toast))
    }

    private var doneView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            Text("All done")
                .font(.serif(44))
                .foregroundStyle(Mist.ink)
            Text(savedCount == 0 ? "No vectors saved this time."
                                 : "\(savedCount) vector\(savedCount == 1 ? "" : "s") saved. Find them on your Shelf.")
                .font(.system(size: 15))
                .foregroundStyle(Mist.muted)
            Spacer()
            Button("Back to Shelf") {
                if let onFinish {
                    onFinish()
                } else {
                    router.showShelf(highlighting: savedIDs)   // Letters · All, the new vectors outlined
                }
            }
            .buttonStyle(.mist)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { MistBackground() }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    private func flash(_ text: String) {
        toast = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if toast == text { toast = nil }
        }
    }
}

// MARK: - Editor

/// Photo-editor style: a big canvas, the chosen tool's options in a glass card,
/// and a glass tool bar at the bottom. The only top action is Save (plus Skip in the guided flow).
///
/// Canvas: the vector, exactly where the letter sits in the crop. Pinch to zoom, drag to move
/// (except while erasing / brushing), double-tap to fit. Compare (bottom right) shows the photo under it.
struct VectorEditorView: View {
    let glyph: Glyph
    var progress: String? = nil                 // "Letter 2 of 5" in the guided flow
    var saveLabel = "Save"
    var onSkip: (() -> Void)? = nil
    var onSaved: (() -> Void)? = nil            // nil = go back after saving

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(AppRouter.self) private var router

    enum Tool: String, CaseIterable, Identifiable {
        case adjust = "Adjust"
        case erase = "Erase"
        case brush = "Brush"
        case color = "Color"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .adjust: "slider.horizontal.3"
            case .erase: "eraser"
            case .brush: "paintbrush.pointed"
            case .color: "paintpalette"
            }
        }
        var paints: Bool { self == .erase || self == .brush }
    }

    @State private var settings: VectorSettings
    @State private var color: Color
    @State private var hue = 0.0                // the inline colour sliders (0–1 each)
    @State private var saturation = 0.0
    @State private var brightness = 0.0
    @State private var picking = false          // eyedropper: tap the photo to take its colour
    @State private var shape: VectorShape?
    @State private var autoThreshold = 0.5
    @State private var isWorking = false
    @State private var didFirstRun = false
    @State private var showPhoto = true        // the original under a light veil; the button turns it off
    @AppStorage("recentVectorColors") private var recentRaw = ""   // colours the user picked before, newest first
    @State private var tool: Tool = .adjust
    @State private var brushSize = 0.04        // on screen, as a fraction of the canvas' long side
    @State private var liveStroke: MaskStroke?
    @State private var pendingStrokes: [MaskStroke] = []

    // zoom + pan of the canvas
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var lastPan: CGSize = .zero

    init(glyph: Glyph, progress: String? = nil, saveLabel: String = "Save",
         onSkip: (() -> Void)? = nil, onSaved: (() -> Void)? = nil) {
        self.glyph = glyph
        self.progress = progress
        self.saveLabel = saveLabel
        self.onSkip = onSkip
        self.onSaved = onSaved
        let saved = glyph.vector
        _settings = State(initialValue: saved?.settings ?? VectorSettings())
        // saved colour, else the last colour the user picked, else the letter's own colour
        let lastPicked = UserDefaults.standard.string(forKey: "recentVectorColors")?
            .split(separator: ",").first.map(String.init)
        let start = Color(hex: saved?.colorHex ?? lastPicked ?? glyph.inkColorHex ?? "#1C1B19")
        _color = State(initialValue: start)
        let hsb = Self.hsb(of: start)
        _hue = State(initialValue: hsb.h)
        _saturation = State(initialValue: hsb.s)
        _brightness = State(initialValue: hsb.b)
        _shape = State(initialValue: saved?.shape)
    }

    private var photo: UIImage? { UIImage(data: glyph.imageData) }

    var body: some View {
        VStack(spacing: 12) {
            workspace
            optionsPanel
                .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
                .padding(16)
                .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .padding(.horizontal, 16)
            toolBar
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
        }
        .background { MistBackground() }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(glyph.character).font(.serif(22)).foregroundStyle(Mist.ink)
                    if let progress {
                        Text(progress).font(.system(size: 11)).foregroundStyle(Mist.muted)
                    }
                }
            }
            if let onSkip {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Skip") { onSkip() }
                        .foregroundStyle(Mist.muted)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(saveLabel) { save() }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(Mist.ink, in: Capsule())
                    .opacity(shape == nil ? 0.4 : 1)
                    .disabled(shape == nil)
            }
        }
        .task(id: settings) { await recompute() }
    }

    // MARK: Workspace (big canvas)

    private var workspace: some View {
        GeometryReader { geo in
            let fit = fittedSize(in: CGSize(width: geo.size.width - 48, height: geo.size.height - 32))
            ZStack {
                canvas
                    .frame(width: fit.width, height: fit.height)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.08), radius: 12, y: 6)
                    .scaleEffect(zoom)
                    .offset(pan)

                if shape == nil {
                    Group {
                        if isWorking {
                            HStack(spacing: 8) { ProgressView(); Text("Making vector…") }
                        } else {
                            Text("No letter shape found.\nTry Adjust → Dark or Light.")
                                .multilineTextAlignment(.center)
                        }
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Mist.ink)
                    .padding(14)
                    .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .clipped()
            .gesture(magnifyGesture)
            .simultaneousGesture(panGesture, including: tool.paints ? .none : .all)
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                withAnimation(.easeOut(duration: 0.2)) { resetView() }
            }, including: tool.paints ? .none : .all)
            .overlay(alignment: .topLeading) {
                if isWorking && shape != nil {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Updating…").font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(Mist.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .glass(Capsule())
                    .padding(16)
                }
            }
            // compare: show the original crop under the vector
            .overlay(alignment: .bottomTrailing) {
                GlassIconButton(systemImage: "photo", size: 44, active: showPhoto,
                                label: showPhoto ? "Hide the original" : "Show the original") {
                    showPhoto.toggle()
                }
                .padding(16)
            }
        }
    }

    /// The crop's aspect ratio fitted into the available space.
    private func fittedSize(in box: CGSize) -> CGSize {
        guard let photo, photo.size.width > 0, photo.size.height > 0,
              box.width > 0, box.height > 0 else { return .zero }
        let aspect = photo.size.width / photo.size.height
        return box.width / box.height > aspect
            ? CGSize(width: box.height * aspect, height: box.height)
            : CGSize(width: box.width, height: box.width / aspect)
    }

    /// White page + (optional) photo + vector on top, always at the crop's own size and position.
    private var canvas: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(.white)
            if let photo, showPhoto {
                Image(uiImage: photo)
                    .resizable()
                Rectangle().fill(Color.white.opacity(0.55))   // veil, so the vector stands out
            }
            GeometryReader { geo in canvasLayer(geo.size) }
        }
    }

    private func canvasLayer(_ size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            if let shape {
                let b = shape.sourceBox
                VectorLetterShape(shape: shape)
                    .fill(color, style: FillStyle(eoFill: true))
                    .frame(width: b.width * size.width, height: b.height * size.height)
                    .offset(x: b.minX * size.width, y: b.minY * size.height)
            }

            ForEach(Array((pendingStrokes + (liveStroke.map { [$0] } ?? [])).enumerated()), id: \.offset) { _, s in
                strokePath(s, size)
                    .stroke(s.add ? Color.green.opacity(0.5) : Color.red.opacity(0.5),
                            style: StrokeStyle(lineWidth: s.radius * 2 * max(size.width, size.height),
                                               lineCap: .round, lineJoin: .round))
            }

            Color.clear
                .contentShape(Rectangle())
                .gesture(paintGesture(size), including: tool.paints ? .all : .none)
                .onTapGesture(coordinateSpace: .local) { loc in
                    if picking && tool == .color { sampleColor(at: loc, in: size) }
                }
        }
    }

    private func strokePath(_ s: MaskStroke, _ size: CGSize) -> Path {
        Path { p in
            guard let first = s.points.first else { return }
            let start = CGPoint(x: first.x * size.width, y: first.y * size.height)
            p.move(to: start)
            if s.points.count == 1 {
                p.addLine(to: CGPoint(x: start.x + 0.1, y: start.y))   // a dot
            }
            for pt in s.points.dropFirst() {
                p.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
            }
        }
    }

    // MARK: Gestures

    private func paintGesture(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard size.width > 0, size.height > 0 else { return }
                let p = NPoint(x: Double(value.location.x / size.width), y: Double(value.location.y / size.height))
                if liveStroke == nil {
                    // brush keeps the same size on screen at any zoom
                    liveStroke = MaskStroke(add: tool == .brush, radius: brushSize / Double(zoom), points: [p])
                } else {
                    liveStroke?.points.append(p)
                }
            }
            .onEnded { _ in
                if let s = liveStroke {
                    pendingStrokes.append(s)
                    settings.strokes.append(s)   // triggers recompute
                }
                liveStroke = nil
            }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                liveStroke = nil   // a pinch shouldn't leave a stray brush mark
                zoom = min(max(lastZoom * value.magnification, 1), 8)
            }
            .onEnded { _ in
                lastZoom = zoom
                if zoom <= 1.01 { withAnimation(.easeOut(duration: 0.2)) { resetView() } }
            }
    }

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                pan = CGSize(width: lastPan.width + value.translation.width,
                             height: lastPan.height + value.translation.height)
            }
            .onEnded { _ in lastPan = pan }
    }

    private func resetView() {
        zoom = 1
        lastZoom = 1
        pan = .zero
        lastPan = .zero
    }

    // MARK: Bottom: options + tools

    private var toolBar: some View {
        HStack(spacing: 2) {
            ForEach(Tool.allCases) { t in
                Button {
                    tool = t
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon).font(.system(size: 19))
                        Text(t.rawValue).font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Mist.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(tool == t ? Mist.ink.opacity(0.08) : Color.clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .glass(Capsule())
    }

    @ViewBuilder
    private var optionsPanel: some View {
        switch tool {
        case .adjust:
            VStack(alignment: .leading, spacing: 12) {
                // is the letter the darker or the lighter part of the picture?
                HStack {
                    Text("Letter colour").font(.system(size: 14)).foregroundStyle(Mist.muted)
                    Spacer()
                    MistSegmented(selection: $settings.ink,
                                  options: [VectorSettings.Ink.auto, .dark, .light]) { ink in
                        switch ink {
                        case .auto: "Auto"
                        case .dark: "Dark"
                        case .light: "Light"
                        }
                    }
                }
                HStack(spacing: 10) {
                    Text("Threshold").font(.system(size: 14)).foregroundStyle(Mist.muted)
                    Slider(value: Binding(
                        get: { settings.threshold ?? autoThreshold },
                        set: { settings.threshold = $0 }
                    ), in: 0.02...0.98)
                    // always movable: it starts at the automatic value; Auto goes back to it
                    Button("Auto") { settings.threshold = nil }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(settings.threshold == nil ? Color.white : Mist.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(settings.threshold == nil ? Mist.ink : Mist.ink.opacity(0.08), in: Capsule())
                    .buttonStyle(.plain)
                }
                HStack(spacing: 10) {
                    Text("Smooth").font(.system(size: 14)).foregroundStyle(Mist.muted)
                    Slider(value: $settings.smoothness, in: 0...1)
                }
            }

        case .erase, .brush:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("Size").font(.system(size: 14)).foregroundStyle(Mist.muted)
                    Circle().frame(width: 6, height: 6).foregroundStyle(Mist.muted)
                    Slider(value: $brushSize, in: 0.01...0.12)
                    Circle().frame(width: 18, height: 18).foregroundStyle(Mist.muted)
                }
                HStack {
                    Text(tool == .erase ? "Draw over parts that aren't the letter."
                                        : "Draw to fill in missing parts.")
                        .font(.system(size: 13))
                        .foregroundStyle(Mist.muted)
                    Spacer()
                    Button {
                        if !settings.strokes.isEmpty { settings.strokes.removeLast() }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .accessibilityLabel("Undo")
                    .disabled(settings.strokes.isEmpty)
                    Button("Clear") { settings.strokes = [] }
                        .disabled(settings.strokes.isEmpty)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Mist.ink)
            }

        case .color:
            // everything inline, so the letter stays in view while you choose
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        picking.toggle()
                        if picking { showPhoto = true }
                    } label: {
                        Image(systemName: "eyedropper")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(picking ? Color.white : Mist.ink)
                            .frame(width: 34, height: 34)
                            .background(picking ? Mist.ink : Mist.ink.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Pick a colour from the photo")

                    swatches(([glyph.inkColorHex].compactMap { $0 } + recentColors
                              + ["#1C1B19", "#FFFFFF", "#B0484C", "#D4A72C", "#3B4A78", "#2E7D5B"]).uniqued())
                }
                if picking {
                    Text("Tap the photo to take its colour.")
                        .font(.system(size: 12))
                        .foregroundStyle(Mist.muted)
                }
                GradientSlider(value: $hue,
                               colors: stride(from: 0.0, through: 1.0, by: 1.0 / 6).map {
                                   Color(hue: $0, saturation: 0.9, brightness: 0.95)
                               })
                GradientSlider(value: $saturation,
                               colors: [Color(hue: hue, saturation: 0, brightness: brightness),
                                        Color(hue: hue, saturation: 1, brightness: brightness)])
                GradientSlider(value: $brightness,
                               colors: [.black, Color(hue: hue, saturation: saturation, brightness: 1)])
            }
            .onChange(of: hue) { _, _ in color = Color(hue: hue, saturation: saturation, brightness: brightness) }
            .onChange(of: saturation) { _, _ in color = Color(hue: hue, saturation: saturation, brightness: brightness) }
            .onChange(of: brightness) { _, _ in color = Color(hue: hue, saturation: saturation, brightness: brightness) }
        }
    }

    /// Set the colour from a swatch or the eyedropper, and move the sliders to match.
    private func setColor(_ c: Color) {
        let hsb = Self.hsb(of: c)
        // keep the hue where it was for greys (they have no hue)
        if hsb.s > 0.01 { hue = hsb.h }
        saturation = hsb.s
        brightness = hsb.b
        color = c
    }

    static func hsb(of c: Color) -> (h: Double, s: Double, b: Double) {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (Double(h), Double(s), Double(b))
    }

    /// Eyedropper: the average colour of a small spot of the photo under the finger.
    private func sampleColor(at p: CGPoint, in size: CGSize) {
        guard let cg = photo?.cgImage, size.width > 0, size.height > 0 else { return }
        let x = Int(p.x / size.width * CGFloat(cg.width)), y = Int(p.y / size.height * CGFloat(cg.height))
        let r = max(1, min(cg.width, cg.height) / 60)
        let spot = CGRect(x: x - r, y: y - r, width: r * 2 + 1, height: r * 2 + 1)
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard !spot.isNull, let piece = cg.cropping(to: spot) else { return }
        var px = [UInt8](repeating: 0, count: 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium   // squeezing the spot into 1 pixel averages it
            ctx.draw(piece, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard ok else { return }
        setColor(Color(red: Double(px[0]) / 255, green: Double(px[1]) / 255, blue: Double(px[2]) / 255))
        picking = false
    }

    private var recentColors: [String] { recentRaw.split(separator: ",").map(String.init) }

    /// One scrolling row of colour dots: this letter's own colour, colours you picked before, then basics.
    private func swatches(_ hexes: [String]) -> some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(hexes, id: \.self) { hex in
                        Button { setColor(Color(hex: hex)) } label: {
                            Circle()
                                .fill(Color(hex: hex))
                                .overlay(Circle().stroke(Mist.line, lineWidth: 1))
                                .frame(width: 28, height: 28)
                                .padding(3)
                                .overlay(Circle().stroke(Mist.ink, lineWidth: color.hexString == hex ? 2 : 0))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Colour \(hex)")
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    /// Remember the colour: newest first, at most 8.
    private func rememberColor(_ hex: String) {
        recentRaw = ([hex] + recentColors.filter { $0 != hex }).prefix(8).joined(separator: ",")
    }

    // MARK: Work

    private func recompute() async {
        if didFirstRun {
            try? await Task.sleep(for: .milliseconds(120))   // wait until sliders settle
        } else {
            didFirstRun = true                               // first time: show the vector right away
        }
        guard !Task.isCancelled, let cg = photo?.cgImage else { return }
        isWorking = true
        defer { isWorking = false }
        let s = settings
        let result = await Task.detached(priority: .userInitiated) {
            Vectorizer.vectorize(cg, settings: s)
        }.value
        guard !Task.isCancelled else { return }
        shape = result.shape
        autoThreshold = result.autoThreshold
        pendingStrokes = []
    }

    /// Save, then move on: next letter in the guided flow, otherwise back to the letter.
    private func save() {
        guard let shape else { return }
        glyph.vector = VectorLetter(shape: shape, settings: settings, colorHex: color.hexString)
        // the colour the user chose decides where the letter sits on the Colors tab
        if let name = LetterColors.name(hex: color.hexString) { glyph.colorName = name }
        try? modelContext.save()
        rememberColor(color.hexString)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if let onSaved {
            onSaved()
        } else {
            router.showToast("“\(glyph.character)” saved")
            dismiss()
        }
    }
}

// MARK: - Shape + export types

/// Draws a VectorShape in any frame (aspect kept). Fill with eoFill: true.
struct VectorLetterShape: Shape {
    let shape: VectorShape
    func path(in rect: CGRect) -> Path {
        Vectorizer.path(for: shape, in: rect)
    }
}

nonisolated struct SVGExport: Transferable, Sendable {
    let svg: String
    let name: String
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .svg) { Data($0.svg.utf8) }
            .suggestedFileName { "\($0.name).svg" }
    }
}

nonisolated struct PNGExport: Transferable, Sendable {
    let data: Data
    let name: String
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.data }
            .suggestedFileName { "\($0.name).png" }
    }
}

extension Array where Element: Hashable {
    /// Same order, duplicates removed.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

// MARK: - Colour slider

/// A slider drawn on a colour gradient (hue, saturation, brightness).
struct GradientSlider: View {
    @Binding var value: Double   // 0–1
    let colors: [Color]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .overlay(Capsule().stroke(Mist.line, lineWidth: 1))
                    .frame(height: 14)
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Mist.ink.opacity(0.4), lineWidth: 1))
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .frame(width: 24, height: 24)
                    .offset(x: CGFloat(value) * max(w - 24, 0))
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        guard w > 24 else { return }
                        value = min(max(Double((g.location.x - 12) / (w - 24)), 0), 1)
                    }
            )
        }
        .frame(height: 28)
    }
}
