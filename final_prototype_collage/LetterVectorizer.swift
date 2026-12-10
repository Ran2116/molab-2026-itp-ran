//
//  LetterVectorizer.swift
//
//  Letter crop  →  auto mask (editable)  →  vector outline.
//
//  • LetterVectorizer.autoMask(for:options:) – guesses which pixels are the letter (DetectOptions:
//      ink, threshold, noise cleanup)
//      (best of 8 colour channels + Otsu, then removes specks, neighbour slivers, frames)
//  • LetterMask                       – the black/white mask the eraser/brush edits
//  • LetterVectorizer.trace(_:)       – mask → VectorLetter (Vision contours, smoothed)
//  • LetterVectorizer.mask(from:)     – VectorLetter → mask, to edit a saved letter again
//
//  A saved letter keeps only the photo crop + the VectorLetter.
//  "Cut out" = photo clipped by the outline, "Color" = outline filled with a color.
//

import SwiftUI
import UIKit
import Vision

// MARK: - Stored vector data

/// A letter's outline. Codable so it can be saved inside a Glyph (as JSON in vectorData).
nonisolated struct VectorLetter: Codable, Equatable, Sendable {
    /// Coordinate space of the contours (pixels of the processed crop).
    var size: CGSize
    /// Closed contours, y-down. Outer shapes and holes are mixed; fill with even-odd.
    var contours: [[CGPoint]]
    /// Draw with curves (true) or straight segments (false).
    var smooth: Bool

    private enum Segment {
        case move(CGPoint)
        case line(CGPoint)
        case curve(CGPoint, CGPoint, CGPoint) // to, control1, control2
        case close
    }

    private func segments() -> [Segment] {
        var out: [Segment] = []
        for pts in contours where pts.count >= 3 {
            let n = pts.count
            out.append(.move(pts[0]))
            if smooth {
                // Closed Catmull-Rom spline → cubic Béziers
                for i in 0..<n {
                    let p0 = pts[(i - 1 + n) % n], p1 = pts[i]
                    let p2 = pts[(i + 1) % n],     p3 = pts[(i + 2) % n]
                    let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
                    let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                    out.append(.curve(p2, c1, c2))
                }
            } else {
                for p in pts.dropFirst() { out.append(.line(p)) }
            }
            out.append(.close)
        }
        return out
    }

    /// Path in the letter's own coordinate space.
    var rawPath: CGPath {
        let path = CGMutablePath()
        for s in segments() {
            switch s {
            case .move(let p):              path.move(to: p)
            case .line(let p):              path.addLine(to: p)
            case .curve(let p, let a, let b): path.addCurve(to: p, control1: a, control2: b)
            case .close:                    path.closeSubpath()
            }
        }
        return path
    }

    /// Path scaled to fit (aspect-fit, centered) inside a rect.
    func path(fitting rect: CGRect) -> CGPath {
        guard size.width > 0, size.height > 0 else { return CGMutablePath() }
        let s = min(rect.width / size.width, rect.height / size.height)
        let ox = rect.midX - size.width * s / 2
        let oy = rect.midY - size.height * s / 2
        var t = CGAffineTransform(translationX: ox, y: oy).scaledBy(x: s, y: s)
        return rawPath.copy(using: &t) ?? rawPath
    }

    /// Standalone SVG document.
    func svg(fillHex: String = "#000000") -> String {
        func f(_ v: CGFloat) -> String { String(format: "%.1f", v) }
        var d = ""
        for s in segments() {
            switch s {
            case .move(let p):  d += "M\(f(p.x)) \(f(p.y))"
            case .line(let p):  d += "L\(f(p.x)) \(f(p.y))"
            case .curve(let p, let a, let b):
                d += "C\(f(a.x)) \(f(a.y)) \(f(b.x)) \(f(b.y)) \(f(p.x)) \(f(p.y))"
            case .close:        d += "Z"
            }
        }
        return """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(f(size.width)) \(f(size.height))">
        <path fill="\(fillHex)" fill-rule="evenodd" d="\(d)"/>
        </svg>
        """
    }
}

/// SwiftUI shape. Use: VectorLetterShape(letter: v).fill(.red, style: FillStyle(eoFill: true))
nonisolated struct VectorLetterShape: Shape {
    let letter: VectorLetter
    func path(in rect: CGRect) -> Path { Path(letter.path(fitting: rect)) }
}

// MARK: - Editable mask

/// Black/white mask at working size. 255 = letter, 0 = background. Row 0 is the top.
nonisolated struct LetterMask: Equatable, Sendable {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]? = nil) {
        self.width = width
        self.height = height
        self.pixels = pixels ?? [UInt8](repeating: 0, count: width * height)
    }

    var isEmpty: Bool { !pixels.contains(255) }

    /// One round dab. value 255 = brush (add), 0 = eraser.
    mutating func stamp(at p: CGPoint, radius: CGFloat, value: UInt8) {
        let r = max(0.5, radius), r2 = r * r
        let x0 = max(0, Int((p.x - r).rounded(.down))), x1 = min(width - 1, Int((p.x + r).rounded(.up)))
        let y0 = max(0, Int((p.y - r).rounded(.down))), y1 = min(height - 1, Int((p.y + r).rounded(.up)))
        guard x0 <= x1, y0 <= y1 else { return }
        for y in y0...y1 {
            let dy = CGFloat(y) + 0.5 - p.y
            for x in x0...x1 {
                let dx = CGFloat(x) + 0.5 - p.x
                if dx * dx + dy * dy <= r2 { pixels[y * width + x] = value }
            }
        }
    }

    /// Dabs along a line, so fast finger moves leave no gaps.
    mutating func stroke(from a: CGPoint, to b: CGPoint, radius: CGFloat, value: UInt8) {
        let dist = hypot(b.x - a.x, b.y - a.y)
        let steps = max(1, Int(dist / max(1, radius / 3)))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            stamp(at: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), radius: radius, value: value)
        }
    }

    /// Gray image (for Vision).
    func grayImage(ink: UInt8, background: UInt8) -> CGImage? {
        var px = pixels.map { $0 > 127 ? ink : background }
        return px.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: width, height: height,
                      bitsPerComponent: 8, bytesPerRow: width,
                      space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()
        }
    }

    /// Editor overlay: clear over the letter, dark over the background.
    func dimOverlay(opacity: UInt8 = 165) -> CGImage? {
        var px = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) where pixels[i] <= 127 { px[i * 4 + 3] = opacity }   // premultiplied black
        return Self.rgbaImage(&px, width, height)
    }

    /// White where the letter is, transparent elsewhere (use with SwiftUI .mask).
    func alphaImage() -> CGImage? {
        var px = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) where pixels[i] > 127 {
            px[i * 4] = 255; px[i * 4 + 1] = 255; px[i * 4 + 2] = 255; px[i * 4 + 3] = 255
        }
        return Self.rgbaImage(&px, width, height)
    }

    private static func rgbaImage(_ px: inout [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        px.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: w, height: h,
                      bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }
}

// MARK: - Detection settings

nonisolated enum InkMode: Hashable, Sendable {
    case auto    // best of 8 colour channels (works for coloured signs)
    case dark    // brightness only: letter darker than the background
    case light   // brightness only: letter lighter than the background
}

/// The knobs in the editor's Detect panel.
nonisolated struct DetectOptions: Equatable, Sendable {
    var ink: InkMode = .auto
    /// nil = automatic (Otsu). 0...1 = manual threshold.
    var threshold: Double? = nil
    /// 0...4 – how hard to remove specks (0 = keep everything, 4 = strong).
    var noise: Int = 1
}

// MARK: - Vectorizer

nonisolated enum LetterVectorizer {

    /// Long side of the working mask, in pixels (small crops are upscaled → smoother outlines).
    static let workingSide: CGFloat = 400
    /// Shapes smaller than this fraction of the crop are ignored when tracing. Holes use 1/4.
    static let minAreaFraction: Float = 0.0015
    /// Polygon simplification before smoothing (fraction of the crop).
    static let simplify: Float = 0.002

    /// Working mask size for a crop of this size.
    static func workingSize(width: Int, height: Int) -> (w: Int, h: Int) {
        let scale = workingSide / CGFloat(max(width, height, 1))
        return (max(8, Int((CGFloat(width) * scale).rounded())),
                max(8, Int((CGFloat(height) * scale).rounded())))
    }

    /// Auto guess of the letter pixels. Empty mask if nothing clear was found (user can brush it in).
    static func autoMask(for cg: CGImage, options: DetectOptions = DetectOptions()) -> LetterMask {
        let (w, h) = workingSize(width: cg.width, height: cg.height)
        guard let rgb = renderRGB(cg, w, h),
              var mask = pickMask(rgb, w, h, options) else { return LetterMask(width: w, height: h) }
        let noise = min(max(options.noise, 0), 4)
        for _ in 0..<noise { mask = erode(mask, w, h) }    // opening: removes specks thinner than ~2×noise px
        for _ in 0..<noise { mask = dilate(mask, w, h) }
        mask = closing(mask, w, h)                         // fills pinholes
        let minArea = 0.0005 * pow(3.0, Double(noise))     // and drops small blobs (stronger with noise)
        mask = keepLetterShapes(mask, w, h, minAreaFraction: minArea)
        return LetterMask(width: w, height: h, pixels: mask.map { $0 ? 255 : 0 })
    }

    /// Auto mask + trace in one go (used for letters that have no outline yet).
    static func vectorize(_ cg: CGImage) -> VectorLetter? {   // default settings
        trace(autoMask(for: cg))
    }

    /// Mask → smooth outline. nil if the mask is empty.
    static func trace(_ mask: LetterMask, smooth: Bool = true) -> VectorLetter? {
        guard !mask.isEmpty, let inkBlack = mask.grayImage(ink: 0, background: 255) else { return nil }
        let request = VNDetectContoursRequest()
        request.contrastAdjustment = 1.0
        request.detectsDarkOnLight = true
        request.maximumImageDimension = max(mask.width, mask.height)
        do {
            try VNImageRequestHandler(cgImage: inkBlack, orientation: .up).perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first else { return nil }

        let fw = CGFloat(mask.width), fh = CGFloat(mask.height)
        var contours: [[CGPoint]] = []
        func collect(_ c: VNContour, minArea: Float) {
            guard polygonArea(c.normalizedPoints) >= minArea else { return } // skip blob + its children
            let simplified = (try? c.polygonApproximation(epsilon: simplify)) ?? c
            let pts = simplified.normalizedPoints.map {
                CGPoint(x: CGFloat($0.x) * fw, y: (1 - CGFloat($0.y)) * fh) // flip to y-down
            }
            if pts.count >= 3 { contours.append(pts) }
            for child in c.childContours { collect(child, minArea: minAreaFraction / 4) }
        }
        for top in observation.topLevelContours { collect(top, minArea: minAreaFraction) }
        guard !contours.isEmpty else { return nil }
        return VectorLetter(size: CGSize(width: fw, height: fh), contours: contours, smooth: smooth)
    }

    /// Saved outline → mask, so a saved letter can be edited again.
    static func mask(from vector: VectorLetter) -> LetterMask {
        let w = max(1, Int(vector.size.width.rounded())), h = max(1, Int(vector.size.height.rounded()))
        var px = [UInt8](repeating: 0, count: w * h)
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(h))   // outline is y-down, Core Graphics is y-up
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.addPath(vector.rawPath)
            ctx.fillPath(using: .evenOdd)
        }
        return LetterMask(width: w, height: h, pixels: px.map { $0 > 127 ? 255 : 0 })
    }

    // MARK: Auto mask: best of 8 channels

    private static func pickMask(_ rgb: [UInt8], _ w: Int, _ h: Int, _ o: DetectOptions) -> [Bool]? {
        let n = w * h

        // Dark / light ink chosen by hand: brightness channel with that polarity
        if o.ink != .auto {
            let lum = channel(0, rgb, count: n)
            let t = o.threshold.map { Int($0 * 255) } ?? otsu(lum)
            let dark = o.ink == .dark
            return lum.map { dark ? Int($0) <= t : Int($0) > t }
        }

        var best: (mask: [Bool], score: Double, ch: [UInt8], inkHigh: Bool)? = nil
        for k in 0..<8 {
            let ch = channel(k, rgb, count: n)
            let t = otsu(ch)
            var mask = ch.map { Int($0) > t }
            var inkHigh = true
            if borderInkFraction(mask, w, h) > 0.5 { mask = mask.map { !$0 }; inkHigh = false }   // background = border side

            var inkSum = 0.0, inkN = 0.0, bgSum = 0.0, bgN = 0.0
            for i in 0..<n {
                if mask[i] { inkSum += Double(ch[i]); inkN += 1 } else { bgSum += Double(ch[i]); bgN += 1 }
            }
            let inkFrac = inkN / Double(n)
            guard inkN > 0, bgN > 0, inkFrac > 0.02, inkFrac < 0.7 else { continue }
            // clean separation, and little ink touching the border
            let score = abs(inkSum / inkN - bgSum / bgN) * (1 - borderInkFraction(mask, w, h))
            if score > (best?.score ?? -1) { best = (mask, score, ch, inkHigh) }
        }
        guard let b = best else { return nil }
        // manual threshold: same channel and polarity, different cut-off
        if let t = o.threshold {
            let ti = Int(t * 255)
            return b.ch.map { b.inkHigh ? Int($0) > ti : Int($0) <= ti }
        }
        return b.mask
    }

    private static func borderInkFraction(_ m: [Bool], _ w: Int, _ h: Int) -> Double {
        var on = 0
        for x in 0..<w { if m[x] { on += 1 }; if m[(h - 1) * w + x] { on += 1 } }
        for y in 0..<h { if m[y * w] { on += 1 }; if m[y * w + w - 1] { on += 1 } }
        return Double(on) / Double(2 * (w + h))
    }

    // MARK: Keeping only letter shapes

    private nonisolated struct Comp {
        var area = 0
        var x0: Int, y0: Int, x1: Int, y1: Int   // x1 / y1 exclusive
        var width: Int { x1 - x0 }
        var height: Int { y1 - y0 }
    }

    private static func keepLetterShapes(_ m: [Bool], _ w: Int, _ h: Int, minAreaFraction: Double) -> [Bool] {
        let (labels, comps) = components(m, w, h)
        let minArea = max(4, Int(Double(w * h) * minAreaFraction))

        func edges(_ c: Comp) -> Int {
            (c.x0 == 0 ? 1 : 0) + (c.y0 == 0 ? 1 : 0) + (c.x1 == w ? 1 : 0) + (c.y1 == h ? 1 : 0)
        }

        var candidates = comps.indices.filter { comps[$0].area >= minArea }
        // sign frame / background blob: huge and touching 3+ sides
        let frames = candidates.filter {
            let c = comps[$0]
            return edges(c) >= 3 && c.width > w * 8 / 10 && c.height > h * 8 / 10
        }
        if frames.count < candidates.count { candidates.removeAll { frames.contains($0) } }
        guard let largest = candidates.max(by: { comps[$0].area < comps[$1].area }) else { return m }
        let bigArea = comps[largest].area

        // main strokes; drop thin slivers of neighbour letters at the left/right cut
        var main = candidates.filter { comps[$0].area * 5 >= bigArea }
        main.removeAll { i in
            let c = comps[i]
            return i != largest && (c.x0 == 0 || c.x1 == w) && c.width * 10 < w * 3
        }

        // small pieces only if they sit above/below a main stroke (i-dots, accents)
        var keep = Set(main)
        for i in candidates where !keep.contains(i) {
            let s = comps[i]
            if s.x0 == 0 || s.x1 == w { continue }
            for j in main {
                let mc = comps[j]
                let overlap = min(mc.x1, s.x1) - max(mc.x0, s.x0)
                let gap = max(s.y0 - mc.y1, mc.y0 - s.y1)
                if overlap * 2 > s.width, Double(gap) < 0.6 * Double(mc.height) { keep.insert(i); break }
            }
        }

        return labels.map { $0 >= 0 && keep.contains(Int($0)) }
    }

    /// 4-connected shapes. labels[i] = shape index, or -1 for background.
    private static func components(_ m: [Bool], _ w: Int, _ h: Int) -> ([Int32], [Comp]) {
        var labels = [Int32](repeating: -1, count: m.count)
        var comps: [Comp] = []
        var stack: [Int] = []
        for start in 0..<m.count where m[start] && labels[start] < 0 {
            let id = Int32(comps.count)
            labels[start] = id
            stack.append(start)
            var c = Comp(x0: w, y0: h, x1: 0, y1: 0)
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                c.area += 1
                c.x0 = min(c.x0, x); c.y0 = min(c.y0, y)
                c.x1 = max(c.x1, x + 1); c.y1 = max(c.y1, y + 1)
                if x > 0, m[i - 1], labels[i - 1] < 0 { labels[i - 1] = id; stack.append(i - 1) }
                if x < w - 1, m[i + 1], labels[i + 1] < 0 { labels[i + 1] = id; stack.append(i + 1) }
                if y > 0, m[i - w], labels[i - w] < 0 { labels[i - w] = id; stack.append(i - w) }
                if y < h - 1, m[i + w], labels[i + w] < 0 { labels[i + w] = id; stack.append(i + w) }
            }
            comps.append(c)
        }
        return (labels, comps)
    }

    // MARK: Morphology (3×3 cross)

    private static func closing(_ m: [Bool], _ w: Int, _ h: Int) -> [Bool] { erode(dilate(m, w, h), w, h) }

    private static func erode(_ m: [Bool], _ w: Int, _ h: Int) -> [Bool] {
        var out = [Bool](repeating: false, count: m.count)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard m[i] else { continue }
                // outside the image counts as "on", so letters touching the edge don't shrink there
                out[i] = (x == 0 || m[i - 1]) && (x == w - 1 || m[i + 1])
                      && (y == 0 || m[i - w]) && (y == h - 1 || m[i + w])
            }
        }
        return out
    }

    private static func dilate(_ m: [Bool], _ w: Int, _ h: Int) -> [Bool] {
        var out = m
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard m[i] else { continue }
                if x > 0 { out[i - 1] = true }
                if x < w - 1 { out[i + 1] = true }
                if y > 0 { out[i - w] = true }
                if y < h - 1 { out[i + w] = true }
            }
        }
        return out
    }

    // MARK: Pixels

    /// Draws the crop at w×h and returns its RGBX bytes (row 0 = top).
    private static func renderRGB(_ cg: CGImage, _ w: Int, _ h: Int) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? data : nil
    }

    /// 0 brightness, 1 saturation, 2 R, 3 G, 4 B, 5 greenness, 6 redness, 7 blueness
    private static func channel(_ k: Int, _ px: [UInt8], count n: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: n)
        for i in 0..<n {
            let r = Double(px[i * 4]), g = Double(px[i * 4 + 1]), b = Double(px[i * 4 + 2])
            let v: Double
            switch k {
            case 0: v = 0.299 * r + 0.587 * g + 0.114 * b
            case 1:
                let mx = max(r, g, b), mn = min(r, g, b)
                v = mx == 0 ? 0 : (mx - mn) / mx * 255
            case 2: v = r
            case 3: v = g
            case 4: v = b
            case 5: v = g - (r + b) / 2 + 128
            case 6: v = r - (g + b) / 2 + 128
            default: v = b - (r + g) / 2 + 128
            }
            out[i] = UInt8(min(max(v, 0), 255))
        }
        return out
    }

    private static func otsu(_ ch: [UInt8]) -> Int {
        var hist = [Int](repeating: 0, count: 256)
        for v in ch { hist[Int(v)] += 1 }
        let total = ch.count
        var sumAll = 0.0
        for i in 0..<256 { sumAll += Double(i * hist[i]) }
        var sumB = 0.0, wB = 0.0, best = 0.0, threshold = 0
        for t in 0..<256 {
            wB += Double(hist[t])
            if wB == 0 { continue }
            let wF = Double(total) - wB
            if wF == 0 { break }
            sumB += Double(t * hist[t])
            let mB = sumB / wB, mF = (sumAll - sumB) / wF
            let between = wB * wF * (mB - mF) * (mB - mF)
            if between > best { best = between; threshold = t }
        }
        return threshold
    }

    private static func polygonArea(_ p: [SIMD2<Float>]) -> Float {
        guard p.count > 2 else { return 0 }
        var s: Float = 0
        for i in 0..<p.count {
            let a = p[i], b = p[(i + 1) % p.count]
            s += a.x * b.y - b.x * a.y
        }
        return abs(s) / 2
    }
}
