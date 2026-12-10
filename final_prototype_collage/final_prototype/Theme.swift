import SwiftUI

// MARK: - Design tokens ("Poet": deep cobalt ink on pale cool grey, everything lowercase)

enum Mist {
    static let paper = Color(hex: "#EAECEC")           // page background (pale cool grey)
    static let ink = Color(hex: "#25338A")             // cobalt: text, selected controls, buttons
    static let accent = Color(hex: "#25338A")          // same cobalt (this style has one colour)
    static let card = Color(hex: "#F3F5F5")            // pale tiles: buttons, panels, rows
    static let edge = Color(hex: "#FBFCFC")            // white edge on tiles, paper border on cut-outs
    static let muted = Color(hex: "#25338A").opacity(0.5)    // secondary text
    static let line = Color(hex: "#25338A").opacity(0.14)    // hairlines between rows
    static let faint = Color(hex: "#25338A").opacity(0.45)   // "not found" dot
    static let tile = Color(hex: "#F3F5F5")            // rows and fields
    static let canvas = Color(hex: "#F8F9F9")          // drawing canvases
    static let shadow = Color(hex: "#3C372D")          // warm shadow tone
}

extension Font {
    /// Titles: Sunshiney (bundled, hand-written). Falls back to the system rounded font if the file isn't in the app.
    static func serif(_ size: CGFloat) -> Font {
        FontCheck.sunshiney ? .custom("Sunshiney-Regular", size: size) : .system(size: size, weight: .medium, design: .rounded)
    }

    /// Everything else: DM Mono (bundled), or the system monospaced font if it's missing.
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        guard FontCheck.dmMono else { return .system(size: size, weight: weight, design: .monospaced) }
        switch weight {
        case .medium, .semibold, .bold, .heavy, .black: return .custom("DMMono-Medium", size: size)
        default: return .custom("DMMono-Regular", size: size)
        }
    }
}

/// Whether the bundled fonts were registered (Info › "Fonts provided by application").
enum FontCheck {
    static let dmMono = UIFont(name: "DMMono-Regular", size: 12) != nil
    static let sunshiney = UIFont(name: "Sunshiney-Regular", size: 12) != nil
}

// MARK: - Background

/// Plain pale grey behind every page. (`photo` is kept so callers don't change.)
struct MistBackground: View {
    var photo: UIImage? = nil

    var body: some View {
        Mist.paper.ignoresSafeArea()
    }
}

// MARK: - Panels and cut-out cards

extension View {
    /// A pale rounded tile with a white edge and a soft shadow. (Named `glass` from the earlier style, so callers stay the same.)
    func glass<S: InsettableShape>(_ shape: S) -> some View {
        self
            .background(Mist.card, in: shape)
            .overlay(shape.strokeBorder(Mist.edge, lineWidth: 1.5))
            .shadow(color: Mist.shadow.opacity(0.10), radius: 8, y: 6)
    }

    /// A photo cut out like a paper scrap: thin white paper edge, rounded corners, soft shadow, a slight tilt.
    func cutCard(border: CGFloat = 4, tilt: Double = 0) -> some View {
        self
            .clipShape(RoundedRectangle(cornerRadius: max(4, border * 1.6), style: .continuous))
            .padding(border)
            .background(Mist.edge, in: RoundedRectangle(cornerRadius: max(6, border * 2.4), style: .continuous))
            .shadow(color: Mist.shadow.opacity(0.16), radius: 5, y: 4)
            .rotationEffect(.degrees(tilt))
    }

    /// Tape isn't part of this style; kept so callers don't change.
    func tape(width: CGFloat = 70, angle: Double = -4) -> some View { self }
}

/// A small, steady tilt per item (the same item always leans the same way).
func cardTilt(_ key: String, max: Double = 3) -> Double {
    let h = key.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
    return (Double(h % 1000) / 1000 * 2 - 1) * max
}

// MARK: - Round buttons (flat, thin light edge, original colours)

extension View {
    /// Flat round button surface: the pale tile colour with a thin white edge, no shadow.
    /// (Kept the name `roundGlass` so callers stay the same.)
    func roundGlass<S: InsettableShape>(_ shape: S) -> some View {
        self
            .background(Mist.card, in: shape)
            .overlay(shape.strokeBorder(Mist.edge, lineWidth: 1.5))
    }
}

/// The chosen item inside a round bar: filled cobalt, as before.
struct GlassPill: View {
    var body: some View {
        Capsule().fill(Mist.ink)
    }
}

struct GlassIconButton: View {
    let systemImage: String
    var size: CGFloat = 44
    var active = false
    var label: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Doodle(systemImage, size: size * 0.5)
                .foregroundStyle(active ? Color.white : Mist.ink)
                .frame(width: size, height: size)
                .background { if active { Circle().fill(Mist.ink) } }
                .roundGlass(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label ?? systemImage)
    }
}

// MARK: - Buttons

/// The one main action on a page: a big filled cobalt block (or a pale tile).
struct MistButtonStyle: ButtonStyle {
    var dark = true
    func makeBody(configuration: Configuration) -> some View {
        MistButtonBody(configuration: configuration, dark: dark)
    }

    private struct MistButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let dark: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.ui(16, .medium))
                .foregroundStyle(dark ? Color.white : Mist.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background {
                    if dark {
                        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Mist.ink)
                    } else {
                        Color.clear.glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
        }
    }
}

/// Quiet secondary action: just text.
struct MistTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(14, .medium))
            .foregroundStyle(Mist.ink.opacity(configuration.isPressed ? 0.5 : 1))
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == MistButtonStyle {
    static var mist: MistButtonStyle { MistButtonStyle() }
    static var mistLight: MistButtonStyle { MistButtonStyle(dark: false) }
}

extension ButtonStyle where Self == MistTextButtonStyle {
    static var mistText: MistTextButtonStyle { MistTextButtonStyle() }
}

// MARK: - Segmented control

/// Pale tile; the chosen option is a filled cobalt square. Centred on the page.
struct MistSegmented<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let on = option == selection
                Button {
                    withAnimation(.snappy(duration: 0.25)) { selection = option }
                } label: {
                    Text(label(option))
                        .font(.ui(13, .medium))
                        .foregroundStyle(on ? Color.white : Mist.ink)
                        .padding(.horizontal, 16)
                        .frame(height: 40)
                        .background {
                            if on {
                                GlassPill().matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .roundGlass(Capsule())
        .frame(maxWidth: .infinity)   // always centred
    }
}

// MARK: - Page header

/// Big hand-written title in the middle of the page, with an optional quiet line under it ("15 of 26 letters").
struct PageHeader: View {
    let title: String
    var detail: String? = nil
    var size: CGFloat = 40

    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.serif(size))
                .foregroundStyle(Mist.ink)
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail)
                    .font(.ui(12))
                    .foregroundStyle(Mist.muted)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Second-level filter (all · serif · script…, or a · b · c): plain text, the chosen one gets a line under it.
struct UnderlineTab<Leading: View>: View {
    let title: String
    let on: Bool
    var action: () -> Void
    @ViewBuilder var leading: Leading

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            VStack(spacing: 5) {
                HStack(spacing: 6) {
                    leading
                    Text(title)
                        .font(.ui(13, on ? .medium : .regular))
                }
                .foregroundStyle(on ? Mist.ink : Mist.muted)
                HandUnderline()
                    .stroke(on ? Mist.ink : Color.clear, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    .frame(height: 6)
            }
            .fixedSize()
            .padding(.top, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension UnderlineTab where Leading == EmptyView {
    init(title: String, on: Bool, action: @escaping () -> Void) {
        self.title = title
        self.on = on
        self.action = action
        self.leading = EmptyView()
    }
}

/// A label / value row with a hairline under it (letter page details).
struct InfoRow<Value: View, Trailing: View>: View {
    let label: String
    @ViewBuilder var value: Value
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.ui(12))
                .foregroundStyle(Mist.muted)
                .frame(width: 64, alignment: .leading)
            value
                .font(.ui(14, .medium))
                .foregroundStyle(Mist.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .frame(minHeight: 46)
        .overlay(alignment: .bottom) { Rectangle().fill(Mist.line).frame(height: 1) }
        .contentShape(Rectangle())
    }
}

extension InfoRow where Trailing == EmptyView {
    init(label: String, @ViewBuilder value: () -> Value) {
        self.label = label
        self.value = value()
        self.trailing = EmptyView()
    }
}

/// A text link with a hand-drawn underline (the quiet second choice under a main button).
struct UnderlinedLink: View {
    let title: String
    var body: some View {
        VStack(spacing: 1) {
            Text(title)
                .font(.ui(15, .medium))
                .foregroundStyle(Mist.ink)
            HandUnderline()
                .stroke(Mist.ink, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .frame(height: 6)
        }
        .fixedSize()
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

struct HandUnderline: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + 2, y: r.midY + 1))
        p.addCurve(to: CGPoint(x: r.maxX - 2, y: r.midY),
                   control1: CGPoint(x: r.width * 0.25, y: r.midY - 2),
                   control2: CGPoint(x: r.width * 0.6, y: r.midY - 3))
        return p
    }
}

/// The hand-drawn circle with a plus (Collect's one button).
struct HandCirclePlus: Shape {
    func path(in r: CGRect) -> Path {
        let s = min(r.width, r.height) / 96
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * s, y: r.minY + y * s) }
        var p = Path()
        p.move(to: pt(44, 10))
        p.addCurve(to: pt(13, 36), control1: pt(30, 11), control2: pt(16, 20))
        p.addCurve(to: pt(45, 84), control1: pt(9, 56), control2: pt(22, 80))
        p.addCurve(to: pt(85, 52), control1: pt(66, 87), control2: pt(84, 72))
        p.addCurve(to: pt(49, 12), control1: pt(86, 31), control2: pt(70, 14))
        p.addCurve(to: pt(37, 15), control1: pt(44, 12), control2: pt(40, 13))
        p.move(to: pt(48, 32)); p.addLine(to: pt(48, 64))
        p.move(to: pt(32, 48)); p.addLine(to: pt(64, 48))
        return p
    }
}

// MARK: - Letters

/// A letter's picture: the vector if asked for and made, otherwise the photo crop.
struct GlyphArt: View {
    let glyph: Glyph
    var preferVector = false
    var fill = false   // crop fills the frame (tiles) instead of fitting

    var body: some View {
        if preferVector, let v = glyph.vector, v.shape.height > 0 {
            VectorLetterShape(shape: v.shape)
                .fill(Color(hex: v.colorHex), style: FillStyle(eoFill: true))
                .aspectRatio(CGFloat(v.shape.width / v.shape.height), contentMode: .fit)
        } else if let img = UIImage(data: glyph.imageData) {
            Image(uiImage: img)
                .resizable()
                .aspectRatio(contentMode: fill ? .fill : .fit)
        } else {
            Text(glyph.character).font(.serif(28)).foregroundStyle(Mist.ink)
        }
    }
}

/// A–Z shelf tile. Found: the newest crop as a cut-out card. Not found: the letter, faint.
struct LetterTile: View {
    let letter: String
    let glyph: Glyph?
    var count = 0
    var highlighted = false

    var body: some View {
        ZStack {
            if let glyph {
                Color.clear
                    .overlay { GlyphArt(glyph: glyph, fill: true) }
                    .cutCard(border: 4, tilt: cardTilt(letter))
            } else {
                // not found yet: the letter itself, faint
                Text(letter)
                    .font(.serif(letter.count > 1 ? 18 : 30))
                    .foregroundStyle(Mist.ink.opacity(0.22))
                    .accessibilityLabel("\(letter), not found yet")
            }
        }
        .aspectRatio(64.0 / 76.0, contentMode: .fit)
        .overlay(alignment: .topTrailing) {
            if count > 1 {
                Text("\(count)")
                    .font(.ui(11, .bold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 18, minHeight: 18)
                    .padding(.horizontal, 3)
                    .background(Mist.ink, in: Capsule())
                    .offset(x: 6, y: -6)
            }
        }
        .overlay {
            if highlighted {
                RoundedRectangle(cornerRadius: 10).stroke(Mist.accent, lineWidth: 2.5).padding(-5)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Small card in a grid of individual letters (letter page, photo page, summary):
/// the crop as a cut-out card, or the vector on off-white paper.
struct GlyphCard: View {
    let glyph: Glyph
    var showVector = true
    var caption: String? = nil

    var body: some View {
        let vector = showVector && glyph.vector != nil
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(0.84, contentMode: .fit)
                .overlay {
                    if vector {
                        GlyphArt(glyph: glyph, preferVector: true).padding(10)
                    } else {
                        GlyphArt(glyph: glyph, fill: true)
                    }
                }
                .cutCard(border: 4, tilt: cardTilt(glyph.character + (glyph.sourceWord ?? ""), max: 2))
            if let caption {
                Text(caption)
                    .font(.ui(12))
                    .foregroundStyle(Mist.muted)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Photos

/// Loads a stored photo off the main thread, shrunk for display.
struct StoredPhotoImage: View {
    let data: Data
    var maxPixel: CGFloat = 900
    var fill = true

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                Mist.ink.opacity(0.06)
            }
        }
        .task(id: data.count) {
            let d = data, m = maxPixel
            image = await Task.detached(priority: .userInitiated) { PhotoTools.thumbnail(d, maxPixel: m) }.value
        }
    }
}

/// A stored photo with boxes drawn where letters were cut. `highlight` is drawn strongest.
struct SignPhotoView: View {
    let data: Data
    var boxes: [CGRect] = []
    var highlight: CGRect? = nil

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .overlay {
                        GeometryReader { geo in
                            ForEach(Array(boxes.enumerated()), id: \.offset) { _, b in
                                box(b, geo.size, strong: false)
                            }
                            if let highlight { box(highlight, geo.size, strong: true) }
                        }
                    }
            } else {
                Mist.ink.opacity(0.06)
            }
        }
        .task(id: data.count) {
            let d = data
            image = await Task.detached(priority: .userInitiated) { PhotoTools.thumbnail(d, maxPixel: 1400) }.value
        }
    }

    private func box(_ b: CGRect, _ size: CGSize, strong: Bool) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .stroke(Color.white, lineWidth: strong ? 2.5 : 1.2)
            .shadow(color: .black.opacity(0.5), radius: 2)
            .background(Color.white.opacity(strong ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 3))
            .frame(width: b.width * size.width, height: b.height * size.height)
            .offset(x: b.minX * size.width, y: b.minY * size.height)
    }
}

nonisolated enum PhotoTools {
    /// Decodes and shrinks image data so its long side is at most maxPixel.
    static func thumbnail(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let img = UIImage(data: data) else { return nil }
        let s = img.size
        let k = min(1, maxPixel / max(s.width, s.height, 1))
        return img.preparingThumbnail(of: CGSize(width: s.width * k, height: s.height * k)) ?? img
    }

    /// Photo kept with the letters: long side 2048 px, JPEG.
    static func storageData(for image: UIImage, maxSide: CGFloat = 2048) -> Data? {
        let s = image.size
        let k = min(1, maxSide / max(s.width, s.height, 1))
        let size = CGSize(width: (s.width * k).rounded(), height: (s.height * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return small.jpegData(compressionQuality: 0.82)
    }
}

// MARK: - Tab bar

/// Pale tile with Collect / Shelf / Make as three icon squares; the current one is filled cobalt.
/// Only the tabs' root pages show it; pages pushed on top don't.
struct MistTabBar: View {
    var fade = true   // soften the page behind the bar so scrolled content doesn't clash with it
    @Environment(AppRouter.self) private var router

    var body: some View {
        HStack(spacing: 4) {
            tab(.collect, "collect", "camera.viewfinder")
            tab(.shelf, "shelf", "square.grid.2x2")
            tab(.make, "make", "pencil")
        }
        .padding(5)
        .roundGlass(Capsule())
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) {
            if fade {
                LinearGradient(colors: [Mist.paper.opacity(0), Mist.paper.opacity(0.92)],
                               startPoint: .top, endPoint: .center)
                    .padding(.top, -24)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
            }
        }
    }

    private func tab(_ t: AppTab, _ title: String, _ icon: String) -> some View {
        let on = router.tab == t
        return Button {
            router.tab = t
        } label: {
            Doodle(icon, size: 26)
                .foregroundStyle(on ? Color.white : Mist.ink)
                .frame(width: 62, height: 54)
                .background { if on { GlassPill() } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

// MARK: - Toast

/// Short message that slides in at the top.
struct ToastOverlay: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let text {
                    DoodleLabel(text, icon: "checkmark", size: 18)
                        .font(.ui(15, .medium))
                        .foregroundStyle(Mist.ink)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glass(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.3), value: text)
    }
}

// MARK: - Color <-> hex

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
        func byte(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}
