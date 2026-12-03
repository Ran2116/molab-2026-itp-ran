import SwiftUI   // for Path
import UIKit
import Vision
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - Data

/// A point in the photo crop: 0–1, origin top-left.
nonisolated struct NPoint: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
}

/// One eraser or brush stroke. Stored (not baked in), so changing the threshold later
/// keeps the touch-ups: they are replayed on top of the automatic mask every time.
nonisolated struct MaskStroke: Codable, Hashable, Sendable {
    var add: Bool          // true = brush (adds to the letter), false = eraser
    var radius: Double     // fraction of the crop's long side
    var points: [NPoint]
}

/// The knobs the user can turn, plus their touch-ups. Saved with the vector so it reopens the same way.
nonisolated struct VectorSettings: Codable, Equatable, Hashable, Sendable {
    enum Ink: String, Codable, CaseIterable, Sendable {
        case auto, dark, light   // which part of the crop is the letter
    }
    var ink: Ink = .auto
    var threshold: Double? = nil   // 0–1; nil = automatic (Otsu)
    var smoothness: Double = 0.4   // 0–1
    var strokes: [MaskStroke] = []
}

/// A letter's outline, trimmed to the letter. Points are in the shape's own space
/// (0...width, 0...height, origin top-left). Several contours = outer shape + holes (even-odd fill).
nonisolated struct VectorShape: Codable, Equatable, Sendable {
    var width: Double
    var height: Double
    var contours: [[CGPoint]]
    var sourceBox: CGRect   // where the letter sits inside the photo crop (0–1, origin top-left)
}

/// What's saved on a Glyph.
nonisolated struct VectorLetter: Codable, Equatable, Sendable {
    var shape: VectorShape
    var settings: VectorSettings
    var colorHex: String
}

nonisolated struct VectorResult: Sendable {
    let shape: VectorShape?
    let autoThreshold: Double   // what "Auto" picked, so the slider can start there
}

// MARK: - Vectorizer

/// Photo crop -> clean letter mask -> smooth edges -> Vision contours -> curves.
///
/// Outline quality comes from three steps:
/// 1. Mask: cleanest of 8 colour channels (or brightness if the user says dark/light ink),
///    then remove specks and slivers of neighbouring letters, fill tiny holes.
/// 2. Smooth: blur the mask and threshold it again, which rounds off pixel stairs and noise.
/// 3. Curves: Vision traces the outline, it's simplified to key points, and those points
///    become Bézier curves, keeping sharp corners sharp.
nonisolated enum Vectorizer {

    private static let workSide = 360.0   // the crop is scaled so its long side is this many pixels

    static func vectorize(_ image: CGImage, settings: VectorSettings) -> VectorResult {
        guard let mask = makeMask(image, settings: settings) else {
            return VectorResult(shape: nil, autoThreshold: 0.5)
        }
        return VectorResult(shape: trace(mask, smoothness: settings.smoothness),
                            autoThreshold: mask.autoThreshold)
    }

    // MARK: 1. Mask

    private struct Mask {
        let w: Int
        let h: Int
        var ink: [Bool]          // true = letter
        let autoThreshold: Double
    }

    private static func makeMask(_ image: CGImage, settings: VectorSettings) -> Mask? {
        let scale = workSide / Double(max(image.width, image.height))
        let w = max(8, Int((Double(image.width) * scale).rounded()))
        let h = max(8, Int((Double(image.height) * scale).rounded()))
        guard let rgb = rgbPixels(of: image, width: w, height: h) else { return nil }
        let n = w * h

        let ch = settings.ink == .auto ? bestChannel(rgb, w, h) : channel(0, rgb, count: n)

        var hist = [Int](repeating: 0, count: 256)
        for v in ch { hist[Int(v)] += 1 }
        let auto = otsu(hist, total: n)
        let t = settings.threshold.map { Int(($0 * 255).rounded()) } ?? auto

        var ink: [Bool]
        switch settings.ink {
        case .dark:
            ink = ch.map { Int($0) <= t }
        case .light:
            ink = ch.map { Int($0) > t }
        case .auto:
            ink = ch.map { Int($0) > t }
            if borderShare(ink, w, h) > 0.5 { ink = ink.map { !$0 } }   // background = what fills the border
        }

        clean(&ink, w, h)
        applyStrokes(&ink, w, h, settings.strokes)   // user's eraser / brush, on top of the auto result
        guard ink.contains(true) else { return nil }
        return Mask(w: w, h: h, ink: ink, autoThreshold: Double(auto) / 255)
    }

    /// Replays eraser / brush strokes as round dabs along each stroke.
    private static func applyStrokes(_ ink: inout [Bool], _ w: Int, _ h: Int, _ strokes: [MaskStroke]) {
        let long = Double(max(w, h))
        for s in strokes {
            let r = max(0.5, s.radius * long)
            let pts = s.points.map { (x: $0.x * Double(w), y: $0.y * Double(h)) }
            guard let first = pts.first else { continue }
            stamp(&ink, w, h, first.x, first.y, r, s.add)
            for i in 1..<pts.count {
                let a = pts[i - 1], b = pts[i]
                let steps = max(1, Int(hypot(b.x - a.x, b.y - a.y) / max(1, r / 3)))
                for k in 1...steps {
                    let t = Double(k) / Double(steps)
                    stamp(&ink, w, h, a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, r, s.add)
                }
            }
        }
    }

    private static func stamp(_ ink: inout [Bool], _ w: Int, _ h: Int,
                              _ cx: Double, _ cy: Double, _ r: Double, _ value: Bool) {
        let x0 = max(0, Int(cx - r)), x1 = min(w - 1, Int(cx + r))
        let y0 = max(0, Int(cy - r)), y1 = min(h - 1, Int(cy + r))
        guard x0 <= x1, y0 <= y1 else { return }
        let r2 = r * r
        for y in y0...y1 {
            let dy = Double(y) + 0.5 - cy
            for x in x0...x1 {
                let dx = Double(x) + 0.5 - cx
                if dx * dx + dy * dy <= r2 { ink[y * w + x] = value }
            }
        }
    }

    /// Drop specks and neighbour slivers; fill tiny holes but keep real counters (O, A, e…).
    private static func clean(_ ink: inout [Bool], _ w: Int, _ h: Int) {
        let (labels, comps) = components(ink, w, h)
        guard let largest = comps.map(\.area).max(), largest > 0 else { return }

        let keep: [Bool] = comps.map { c in
            let tiny = Double(c.area) < Double(largest) * 0.015
            let sideSliver = c.area != largest
                && (c.x0 == 0 || c.x1 == w)
                && Double(c.x1 - c.x0) < Double(w) * 0.3
            return !(tiny || sideSliver)
        }
        for i in 0..<ink.count where labels[i] >= 0 {
            ink[i] = keep[Int(labels[i])]
        }

        let (holeLabels, holes) = components(ink.map { !$0 }, w, h)
        let fill: [Bool] = holes.map { c in
            !c.touchesBorder(w, h) && Double(c.area) < Double(w * h) * 0.004
        }
        for i in 0..<ink.count where holeLabels[i] >= 0 && fill[Int(holeLabels[i])] {
            ink[i] = true
        }
    }

    // MARK: 2 + 3. Smooth and trace

    private static func trace(_ m: Mask, smoothness: Double) -> VectorShape? {
        // black letter on white, with a white margin so every outline closes
        let pad = max(8, Int(Double(max(m.w, m.h)) * 0.12))
        let W = m.w + 2 * pad, H = m.h + 2 * pad
        var px = [UInt8](repeating: 255, count: W * H)
        for y in 0..<m.h {
            for x in 0..<m.w where m.ink[y * m.w + x] {
                px[(y + pad) * W + x + pad] = 0
            }
        }
        guard let gray = grayImage(px, W, H) else { return nil }

        // blur + threshold = smooth edges
        let ci = CIImage(cgImage: gray)
        let blurred = ci.clampedToExtent()
            .applyingGaussianBlur(sigma: 0.6 + smoothness * 5.0)
            .cropped(to: ci.extent)
        let threshold = CIFilter.colorThreshold()
        threshold.inputImage = blurred
        threshold.threshold = 0.5
        guard let smooth = threshold.outputImage else { return nil }

        let request = VNDetectContoursRequest()
        request.detectsDarkOnLight = true
        request.contrastAdjustment = 1.0
        request.maximumImageDimension = max(W, H)
        do {
            try VNImageRequestHandler(ciImage: smooth, options: [:]).perform([request])
        } catch {
            return nil
        }
        guard let obs = request.results?.first else { return nil }

        let epsilon = Float(0.0015 + smoothness * 0.004)   // how much to simplify
        var contours: [[CGPoint]] = []
        for i in 0..<obs.contourCount {
            guard let c = try? obs.contour(at: i),
                  let simple = try? c.polygonApproximation(epsilon: epsilon) else { continue }
            let pts = simple.normalizedPoints.map {
                CGPoint(x: CGFloat($0.x) * CGFloat(W), y: (1 - CGFloat($0.y)) * CGFloat(H))
            }
            guard pts.count >= 3, abs(polygonArea(pts)) > Double(W * H) * 0.0004 else { continue }
            contours.append(pts)
        }
        guard !contours.isEmpty else { return nil }

        // trim to the letter
        let all = contours.flatMap { $0 }
        let minX = all.map(\.x).min()!, maxX = all.map(\.x).max()!
        let minY = all.map(\.y).min()!, maxY = all.map(\.y).max()!
        guard maxX > minX, maxY > minY else { return nil }
        let shifted = contours.map { $0.map { CGPoint(x: $0.x - minX, y: $0.y - minY) } }
        let box = CGRect(x: (minX - CGFloat(pad)) / CGFloat(m.w),
                         y: (minY - CGFloat(pad)) / CGFloat(m.h),
                         width: (maxX - minX) / CGFloat(m.w),
                         height: (maxY - minY) / CGFloat(m.h))
        return VectorShape(width: Double(maxX - minX), height: Double(maxY - minY),
                           contours: shifted, sourceBox: box)
    }

    // MARK: - Curves, drawing, SVG

    /// Closed outline -> cubic Bézier segments (segment i goes from p[i] to p[i+1]).
    /// Sharp corners keep straight handles; gentle turns get smooth Catmull-Rom curves.
    static func curveSegments(_ p: [CGPoint]) -> [(c1: CGPoint, c2: CGPoint, end: CGPoint)] {
        let n = p.count
        guard n >= 3 else { return [] }
        func at(_ i: Int) -> CGPoint { p[((i % n) + n) % n] }

        let corner: [Bool] = (0..<n).map { i in
            let a = at(i - 1), b = at(i), c = at(i + 1)
            let v1x = b.x - a.x, v1y = b.y - a.y, v2x = c.x - b.x, v2y = c.y - b.y
            let l1 = hypot(v1x, v1y), l2 = hypot(v2x, v2y)
            guard l1 > 0, l2 > 0 else { return true }
            return (v1x * v2x + v1y * v2y) / (l1 * l2) < 0.6   // turns sharper than ~53°
        }

        return (0..<n).map { i in
            let p0 = at(i - 1), p1 = at(i), p2 = at(i + 1), p3 = at(i + 2)
            let c1 = corner[i] ? p1 : CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = corner[(i + 1) % n] ? p2 : CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            return (c1, c2, p2)
        }
    }

    /// The outline fitted (aspect kept) into a rect. Fill it with eoFill so holes stay holes.
    static func path(for shape: VectorShape, in rect: CGRect) -> Path {
        let sw = CGFloat(shape.width), sh = CGFloat(shape.height)
        guard sw > 0, sh > 0 else { return Path() }
        let s = min(rect.width / sw, rect.height / sh)
        let ox = rect.minX + (rect.width - sw * s) / 2
        let oy = rect.minY + (rect.height - sh * s) / 2
        func t(_ p: CGPoint) -> CGPoint { CGPoint(x: ox + p.x * s, y: oy + p.y * s) }

        var path = Path()
        for c in shape.contours {
            let segs = curveSegments(c)
            guard let first = c.first, !segs.isEmpty else { continue }
            path.move(to: t(first))
            for seg in segs {
                path.addCurve(to: t(seg.end), control1: t(seg.c1), control2: t(seg.c2))
            }
            path.closeSubpath()
        }
        return path
    }

    /// A standalone SVG file (opens in Illustrator, Figma, browsers).
    static func svg(for shape: VectorShape, colorHex: String) -> String {
        var d = ""
        for c in shape.contours {
            let segs = curveSegments(c)
            guard let f = c.first, !segs.isEmpty else { continue }
            d += String(format: "M%.2f %.2f", f.x, f.y)
            for s in segs {
                d += String(format: "C%.2f %.2f %.2f %.2f %.2f %.2f",
                            s.c1.x, s.c1.y, s.c2.x, s.c2.y, s.end.x, s.end.y)
            }
            d += "Z"
        }
        let size = String(format: "%.2f %.2f", shape.width, shape.height)
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(size)\">"
            + "<path d=\"\(d)\" fill=\"\(colorHex)\" fill-rule=\"evenodd\"/></svg>"
    }

    // MARK: - Image helpers

    private static func rgbPixels(of image: CGImage, width w: Int, height h: Int) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? data : nil
    }

    private static func grayImage(_ px: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                       space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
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

    /// The channel where letter and background differ the most.
    private static func bestChannel(_ rgb: [UInt8], _ w: Int, _ h: Int) -> [UInt8] {
        let n = w * h
        var best: (ch: [UInt8], score: Double)? = nil
        for k in 0..<8 {
            let ch = channel(k, rgb, count: n)
            var hist = [Int](repeating: 0, count: 256)
            for v in ch { hist[Int(v)] += 1 }
            let t = otsu(hist, total: n)
            var inkSum = 0.0, inkN = 0.0, bgSum = 0.0, bgN = 0.0
            for v in ch {
                if Int(v) > t { inkSum += Double(v); inkN += 1 } else { bgSum += Double(v); bgN += 1 }
            }
            guard inkN > 0, bgN > 0 else { continue }
            let score = abs(inkSum / inkN - bgSum / bgN)
            if score > (best?.score ?? -1) { best = (ch, score) }
        }
        return best?.ch ?? channel(0, rgb, count: n)
    }

    private static func otsu(_ hist: [Int], total: Int) -> Int {
        var sumAll = 0.0
        for i in 0..<256 { sumAll += Double(i * hist[i]) }
        var sumB = 0.0, wB = 0.0, best = 0.0, threshold = 127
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

    private static func borderShare(_ m: [Bool], _ w: Int, _ h: Int) -> Double {
        var on = 0
        for x in 0..<w { if m[x] { on += 1 }; if m[(h - 1) * w + x] { on += 1 } }
        for y in 0..<h { if m[y * w] { on += 1 }; if m[y * w + w - 1] { on += 1 } }
        return Double(on) / Double(2 * (w + h))
    }

    private struct Component {
        var area = 0
        var x0: Int, y0: Int, x1 = 0, y1 = 0   // x1 / y1 exclusive
        func touchesBorder(_ w: Int, _ h: Int) -> Bool { x0 == 0 || y0 == 0 || x1 == w || y1 == h }
    }

    /// Connected regions (4-connected). labels[i] = region index, -1 where m[i] is false.
    private static func components(_ m: [Bool], _ w: Int, _ h: Int) -> ([Int32], [Component]) {
        var labels = [Int32](repeating: -1, count: m.count)
        var comps: [Component] = []
        var stack: [Int] = []
        for start in 0..<m.count where m[start] && labels[start] < 0 {
            let id = Int32(comps.count)
            labels[start] = id
            stack.append(start)
            var c = Component(x0: w, y0: h)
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

    private static func polygonArea(_ p: [CGPoint]) -> Double {
        var a = 0.0
        for i in 0..<p.count {
            let j = (i + 1) % p.count
            a += Double(p[i].x * p[j].y - p[j].x * p[i].y)
        }
        return a / 2
    }
}
