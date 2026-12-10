import SwiftUI

/// What the editor hands back for one letter.
nonisolated struct LetterEdit: Equatable, Sendable {
    var mask: LetterMask
    var smooth: Bool
    var colorHex: String
}

/// Adjust one letter's vector. The canvas shows the result (the outline filled with the letter's
/// color) or the photo (bright = kept). Three panels:
///   Detect   – ink / threshold / noise cleanup / smoothing (the main tools)
///   Touch up – eraser and brush for the last bits
///   Color    – the letter's color
/// Done hands back a LetterEdit; Cancel discards everything.
/// Used in the split sheet (right after cutting a word) and from a letter's page in Collection.
struct LetterEditor: View {
    enum Panel: Hashable { case detect, touchUp, color }
    enum Tool: Hashable { case erase, brush }
    enum ViewMode: Hashable { case result, photo }

    static let swatches = ["#000000", "#D62828", "#1D4ED8", "#F4B400", "#15803D", "#EC4899"]

    let photo: UIImage
    var skipped: Binding<Bool>?
    var onDone: (LetterEdit) -> Void

    @State private var mask: LetterMask?
    @State private var smooth: Bool
    @State private var colorHex: String
    @State private var detect = DetectOptions()
    @State private var appliedDetect = DetectOptions()   // settings the current mask came from
    @State private var panel: Panel = .detect
    @State private var viewMode: ViewMode = .result
    @State private var tool: Tool = .erase
    @State private var brushSize: CGFloat = 16          // radius in screen points
    @State private var undoStack: [LetterMask] = []
    @State private var lastPoint: CGPoint?              // in mask pixels, during a stroke
    @State private var cursor: CGPoint?                 // in view points, during a stroke
    @State private var dimImage: CGImage?               // photo view overlay
    @State private var alphaImage: CGImage?             // result view before the outline is ready
    @State private var preview: VectorLetter?
    @State private var revision = 0                     // bumps on every change
    @State private var previewRevision = -1             // revision the preview was made for
    @State private var isWorking = false
    @Environment(\.dismiss) private var dismiss

    /// mask nil = start from the automatic guess.
    init(photo: UIImage, mask: LetterMask?, smooth: Bool = true, colorHex: String = "#000000",
         skipped: Binding<Bool>? = nil, onDone: @escaping (LetterEdit) -> Void) {
        self.photo = photo
        self.skipped = skipped
        self.onDone = onDone
        _mask = State(initialValue: mask)
        _smooth = State(initialValue: smooth)
        _colorHex = State(initialValue: colorHex)
        _alphaImage = State(initialValue: mask?.alphaImage())
    }

    private var isSkipped: Bool { skipped?.wrappedValue ?? false }
    private var fill: Color { Color(hex: colorHex) }

    var body: some View {
        VStack(spacing: 12) {
            Picker("View", selection: $viewMode) {
                Text("Result").tag(ViewMode.result)
                Text("Photo").tag(ViewMode.photo)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 220)

            canvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            controls
        }
        .padding()
        .navigationTitle("Adjust letter")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .interactiveDismissDisabled()   // drawing downwards shouldn't close the sheet
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    if let mask { onDone(LetterEdit(mask: mask, smooth: smooth, colorHex: colorHex)) }
                    dismiss()
                }
                .disabled(mask == nil)
            }
        }
        .task {
            if mask == nil { await runDetect(recordUndo: false) }
        }
        .task(id: detect) {
            guard detect != appliedDetect, mask != nil else { return }
            try? await Task.sleep(for: .milliseconds(120))   // wait until the slider stops
            guard !Task.isCancelled else { return }
            await runDetect(recordUndo: true)
        }
        .task(id: revision) { await refreshPreview() }
        .onChange(of: smooth) { _, _ in revision += 1 }
        .onChange(of: viewMode) { _, _ in refreshImages() }
    }

    // MARK: - Canvas

    private var canvas: some View {
        Image(uiImage: photo)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .opacity(viewMode == .photo ? 1 : 0)
            .background {
                if viewMode == .result { Color.white }
            }
            .overlay {
                if viewMode == .photo {
                    if let dimImage { Image(decorative: dimImage, scale: 1).resizable() }
                } else if lastPoint == nil, previewRevision == revision, let preview {
                    VectorLetterShape(letter: preview).fill(fill, style: FillStyle(eoFill: true))
                } else if let alphaImage {
                    fill.mask { Image(decorative: alphaImage, scale: 1).resizable() }
                }
            }
            .overlay {
                if panel == .touchUp && !isSkipped { drawLayer }
            }
            .overlay {
                if mask == nil || isWorking { ProgressView() }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
            .opacity(isSkipped ? 0.35 : 1)
    }

    private var drawLayer: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(drawGesture(geo.size))

                if let cursor {
                    Circle()
                        .stroke(Color.black.opacity(0.5), lineWidth: 3)
                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                        .frame(width: brushSize * 2, height: brushSize * 2)
                        .position(cursor)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func drawGesture(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard var m = mask, size.width > 0, size.height > 0 else { return }
                let sx = CGFloat(m.width) / size.width, sy = CGFloat(m.height) / size.height
                let p = CGPoint(x: value.location.x * sx, y: value.location.y * sy)
                let radius = brushSize * sx
                let ink: UInt8 = tool == .brush ? 255 : 0

                if let last = lastPoint {
                    m.stroke(from: last, to: p, radius: radius, value: ink)
                } else {
                    pushUndo(m)                               // one undo step per stroke
                    m.stamp(at: p, radius: radius, value: ink)
                }
                lastPoint = p
                cursor = value.location
                mask = m
                refreshImages()
            }
            .onEnded { _ in
                lastPoint = nil
                cursor = nil
                revision += 1
            }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 12) {
            Picker("Panel", selection: $panel) {
                Text("Detect").tag(Panel.detect)
                Text("Touch up").tag(Panel.touchUp)
                Text("Color").tag(Panel.color)
            }
            .pickerStyle(.segmented)

            Group {
                switch panel {
                case .detect: detectPanel
                case .touchUp: touchUpPanel
                case .color: colorPanel
                }
            }
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .top)
            .disabled(isSkipped)

            HStack {
                Button { undo() } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(undoStack.isEmpty)
                Spacer()
                if let skipped {
                    Toggle("Don't save", isOn: skipped)
                        .fixedSize()
                }
            }
            .buttonStyle(.bordered)
        }
        .disabled(isWorking)
    }

    private var detectPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Ink", selection: $detect.ink) {
                Text("Auto").tag(InkMode.auto)
                Text("Dark ink").tag(InkMode.dark)
                Text("Light ink").tag(InkMode.light)
            }
            .pickerStyle(.segmented)

            HStack {
                Toggle("Auto threshold", isOn: Binding(
                    get: { detect.threshold == nil },
                    set: { detect.threshold = $0 ? nil : 0.5 }))
                    .fixedSize()
                if detect.threshold != nil {
                    Slider(value: Binding(get: { detect.threshold ?? 0.5 },
                                          set: { detect.threshold = $0 }),
                           in: 0.05...0.95)
                }
            }

            HStack {
                Text("Noise cleanup")
                Slider(value: Binding(get: { Double(detect.noise) },
                                      set: { detect.noise = Int($0.rounded()) }),
                       in: 0...4, step: 1)
                Text("\(detect.noise)").monospacedDigit().foregroundStyle(.secondary)
            }

            Toggle("Smooth curves", isOn: $smooth)

            Text("Changing ink, threshold or noise redoes the shape. Undo brings back earlier versions.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var touchUpPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Tool", selection: $tool) {
                Text("Erase").tag(Tool.erase)
                Text("Brush").tag(Tool.brush)
            }
            .pickerStyle(.segmented)

            HStack {
                Image(systemName: "circle.fill").font(.system(size: 6))
                Slider(value: $brushSize, in: 4...40)
                Image(systemName: "circle.fill").font(.system(size: 18))
            }
            .foregroundStyle(.secondary)

            Text("Draw on the letter to erase stray bits or fill in missing parts. Switch the view to Photo to see what's really there.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var colorPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ForEach(Self.swatches, id: \.self) { hex in
                    Button { colorHex = hex } label: {
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 32, height: 32)
                            .overlay(Circle().stroke(Color.accentColor, lineWidth: colorHex == hex ? 3 : 0).padding(-4))
                    }
                    .buttonStyle(.plain)
                }
            }
            ColorPicker("Other color", selection: Binding(get: { Color(hex: colorHex) },
                                                         set: { colorHex = $0.hexString }),
                        supportsOpacity: false)
        }
        .padding(.top, 4)
    }

    // MARK: - Actions

    private func pushUndo(_ m: LetterMask) {
        undoStack.append(m)
        if undoStack.count > 30 { undoStack.removeFirst() }
    }

    private func undo() {
        guard let last = undoStack.popLast() else { return }
        mask = last
        changed()
    }

    private func changed() {
        revision += 1
        refreshImages()
    }

    /// Only builds the overlay the current view needs.
    private func refreshImages() {
        guard let mask else { return }
        if viewMode == .photo {
            dimImage = mask.dimOverlay()
        } else {
            alphaImage = mask.alphaImage()
        }
    }

    private func runDetect(recordUndo: Bool) async {
        guard let cg = photo.cgImage else { return }
        let opts = detect
        isWorking = true
        let auto = await Task.detached(priority: .userInitiated) {
            LetterVectorizer.autoMask(for: cg, options: opts)
        }.value
        isWorking = false
        guard !Task.isCancelled else { return }
        if recordUndo, let m = mask { pushUndo(m) }
        mask = auto
        appliedDetect = opts
        changed()
    }

    private func refreshPreview() async {
        guard let m = mask else { return }
        let rev = revision, smooth = self.smooth
        try? await Task.sleep(for: .milliseconds(100))   // wait until strokes settle
        guard !Task.isCancelled else { return }
        let v = await Task.detached(priority: .userInitiated) {
            LetterVectorizer.trace(m, smooth: smooth)
        }.value
        guard !Task.isCancelled else { return }
        preview = v
        previewRevision = rev
    }
}

// MARK: - Color <-> hex (letter colors are stored as "#RRGGBB")

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0
        self.init(red: Double((v >> 16) & 0xFF) / 255,
                  green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255)
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        func c(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }
}
