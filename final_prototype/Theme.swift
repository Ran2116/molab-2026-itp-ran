import SwiftUI

// MARK: - Mist design tokens (from the Figma file "Letter Hunter — v5 · Mist")

enum Mist {
    static let paper = Color(hex: "#F4F4F2")           // page background
    static let ink = Color(hex: "#1C1B19")             // main text, dark buttons
    static let muted = Color(hex: "#8C877E")           // secondary text
    static let line = Color(hex: "#1C1B19").opacity(0.22)    // dashed "not found" outline
    static let faint = Color(hex: "#1C1B19").opacity(0.25)   // "not found" letter
    static let tile = Color.white.opacity(0.6)         // letter tiles, rows
    static let haze = Color(red: 250 / 255, green: 250 / 255, blue: 248 / 255).opacity(0.5)
    static let blobs = [Color(hex: "#8FA8E8"), Color(hex: "#F2A7A0"), Color(hex: "#B9C4F0")]   // airy blue, soft rose, periwinkle
}

extension Font {
    /// Display serif (Apple's New York), used for titles and letters.
    static func serif(_ size: CGFloat) -> Font { .system(size: size, weight: .regular, design: .serif) }
}

// MARK: - Background

/// Soft colour fog behind every page. With a photo, the photo itself is blurred into the fog
/// (like the Mist home screen); without one, a smooth wash of the three Mist colours.
struct MistBackground: View {
    var photo: UIImage? = nil

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                Mist.paper
                if let photo {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFill()
                        .frame(width: w * 1.3, height: h * 1.3)
                        .blur(radius: 50)
                        .frame(width: w, height: h)
                        .clipped()
                } else {
                    SoftFog(width: w, height: h)
                }
                Mist.haze
            }
        }
        .ignoresSafeArea()
    }
}

/// One smooth wash of the three Mist colours, with no visible blobs.
/// iOS 18+: a mesh gradient (colours melt into each other). iOS 17: big overlapping shapes, heavily blurred.
private struct SoftFog: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        if #available(iOS 18.0, *) {
            let a = Mist.blobs[0], b = Mist.blobs[1], c = Mist.blobs[2], w = Color.white
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.55, 0.5], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1]
            ], colors: [
                a, w.mix(a, 0.5), w.mix(b, 0.6),
                w.mix(a, 0.45), w, b,
                c, w.mix(c, 0.55), w.mix(b, 0.45)
            ], smoothsColors: true)
            .blur(radius: 30)
            .frame(width: width * 1.2, height: height * 1.2)
            .frame(width: width, height: height)
            .clipped()
        } else {
            ZStack {
                Color.white
                Ellipse().fill(Mist.blobs[0])
                    .frame(width: width * 1.5, height: height * 0.9)
                    .position(x: width * 0.1, y: height * 0.15)
                Ellipse().fill(Mist.blobs[1])
                    .frame(width: width * 1.4, height: height * 0.9)
                    .position(x: width * 0.95, y: height * 0.5)
                Ellipse().fill(Mist.blobs[2])
                    .frame(width: width * 1.6, height: height * 0.8)
                    .position(x: width * 0.25, y: height * 0.95)
            }
            .opacity(0.8)
            .blur(radius: 110)
            .frame(width: width, height: height)
            .clipped()
        }
    }
}

private extension Color {
    /// This colour blended toward another (0 = this, 1 = other).
    func mix(_ other: Color, _ t: Double) -> Color {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        UIColor(self).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        UIColor(other).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let k = CGFloat(t)
        return Color(red: Double(r1 + (r2 - r1) * k), green: Double(g1 + (g2 - g1) * k), blue: Double(b1 + (b2 - b1) * k))
    }
}

// MARK: - Glass

extension View {
    /// Frosted white glass: 45% white over blur, thin white edge.
    func glass<S: Shape>(_ shape: S) -> some View {
        self
            .background(Color.white.opacity(0.45), in: shape)
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.stroke(Color.white.opacity(0.7), lineWidth: 1))
    }
}

/// Round glass button with an SF Symbol.
struct GlassIconButton: View {
    let systemImage: String
    var size: CGFloat = 44
    var active = false
    var label: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(active ? Color.white : Mist.ink)
                .frame(width: size, height: size)
                .background(active ? Mist.ink : Color.clear, in: Circle())
                .glass(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label ?? systemImage)
    }
}

// MARK: - Buttons

/// The one main action on a page: a big capsule. Dark on light pages, white on photos.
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
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(dark ? Color.white : Mist.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(dark ? Mist.ink : Color.white, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
        }
    }
}

/// Quiet secondary action: just text.
struct MistTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Mist.ink.opacity(configuration.isPressed ? 0.5 : 0.75))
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

/// Glass capsule; the chosen option is a dark pill (Signs / Letters in the Figma).
struct MistSegmented<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let on = option == selection
                Button {
                    withAnimation(.snappy(duration: 0.25)) { selection = option }
                } label: {
                    Text(label(option))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(on ? Color.white : Mist.ink)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background {
                            if on {
                                Capsule().fill(Mist.ink).matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .glass(Capsule())
    }
}

// MARK: - Page header

/// Big serif title with a quiet note on the right ("Shelf … 19 of 26 letters").
struct PageHeader: View {
    let title: String
    var detail: String? = nil
    var size: CGFloat = 44

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.serif(size))
                .foregroundStyle(Mist.ink)
            Spacer()
            if let detail {
                Text(detail)
                    .font(.system(size: 15))
                    .foregroundStyle(Mist.muted)
            }
        }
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

/// A–Z shelf tile. Found: the newest crop fills the tile. Not found: dashed outline + faint letter.
struct LetterTile: View {
    let letter: String
    let glyph: Glyph?
    var count = 0
    var highlighted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack {
            if let glyph {
                Color.clear
                    .overlay { GlyphArt(glyph: glyph, fill: true) }
                    .clipShape(shape)
                    .shadow(color: Color(red: 40 / 255, green: 30 / 255, blue: 20 / 255).opacity(0.14), radius: 6, y: 6)
            } else {
                shape.strokeBorder(Mist.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                Text(letter)
                    .font(.serif(letter.count > 1 ? 18 : 28))
                    .foregroundStyle(Mist.faint)
            }
        }
        .aspectRatio(64.0 / 76.0, contentMode: .fit)
        .overlay(alignment: .bottomTrailing) {
            if count > 1 {
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Mist.ink)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .glass(Capsule())
                    .padding(4)
            }
        }
        .overlay {
            if highlighted {
                shape.stroke(Mist.ink, lineWidth: 2).padding(-3)
            }
        }
        .contentShape(shape)
    }
}

/// Small tile in a grid of individual letters (letter page, photo page, summary).
struct GlyphCard: View {
    let glyph: Glyph
    var showVector = true
    var caption: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .overlay { GlyphArt(glyph: glyph, preferVector: showVector).padding(10) }
                .aspectRatio(0.84, contentMode: .fit)
                .background(Mist.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if glyph.vector != nil {
                        Image(systemName: "scribble.variable")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Mist.muted)
                            .padding(7)
                    }
                }
            if let caption {
                Text(caption)
                    .font(.system(size: 12))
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

/// Glass capsule with Collect / Shelf / Map / Make.
/// Only the tabs' root pages show it; pages pushed on top don't.
struct MistTabBar: View {
    var fade = true   // soften the page behind the bar so scrolled content doesn't clash with it
    @Environment(AppRouter.self) private var router

    var body: some View {
        HStack(spacing: 2) {
            tab(.collect, "Collect", "camera.viewfinder")
            tab(.shelf, "Shelf", "square.grid.2x2")
            tab(.map, "Map", "mappin.and.ellipse")
            tab(.make, "Make", "paintbrush.pointed")
        }
        .padding(4)
        .glass(Capsule())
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
        Button {
            router.tab = t
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 19))
                Text(title).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Mist.ink)
            .frame(width: 80, height: 52)
            .background(router.tab == t ? Mist.ink.opacity(0.08) : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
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
                    Label(text, systemImage: "checkmark")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Mist.ink)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glass(Capsule())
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
