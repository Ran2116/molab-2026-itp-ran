import UIKit
import Vision
import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

/// One word Vision's ACCURATE path found.
nonisolated struct WordBox: Sendable, Identifiable {
    let id = UUID()
    var text: String
    let pixelRect: CGRect   // padded word area in image pixels (origin top-left)
    var quad: Quad? = nil   // the same area as four corners, following tilted text
}

/// Accurate reads words well and gives good WORD boxes, but no letter boxes.
/// So: accurate finds the words, then we suggest where to cut each word into letters
/// (the user can drag the cuts to fix them).
nonisolated enum WordSplitter {

    /// Redraw camera photos so the pixels are upright (orientation flag applied).
    static func upright(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    // MARK: - 1. Find words (Vision accurate)

    static func readWords(_ cgImage: CGImage) -> [WordBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(cgImage: cgImage, orientation: .up).perform([request])
        } catch {
            return []
        }

        let W = CGFloat(cgImage.width), H = CGFloat(cgImage.height)
        let full = CGRect(x: 0, y: 0, width: W, height: H)
        var result: [(word: WordBox, confidence: Float)] = []

        for obs in request.results ?? [] {
            guard let cand = obs.topCandidates(1).first else { continue }
            let s = cand.string
            var i = s.startIndex
            while i < s.endIndex {
                if s[i].isWhitespace { i = s.index(after: i); continue }
                var j = i
                while j < s.endIndex, !s[j].isWhitespace { j = s.index(after: j) }
                let word = String(s[i..<j])
                if word.contains(where: { $0.isLetter || $0.isNumber }),
                   let obs = try? cand.boundingBox(for: i..<j) {
                    let b = obs.boundingBox
                    var rect = CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H)
                    // Vision's boxes often cut off descenders (the tail of y, g, p) and tall tops,
                    // so leave more room above and below than at the sides
                    let padX = rect.height * 0.1
                    let padY = rect.height * 0.3
                    rect = rect.insetBy(dx: -padX, dy: -padY).intersection(full).integral
                    // the four corners follow the text when it's tilted
                    func px(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * W, y: (1 - p.y) * H) }
                    let raw = Quad(tl: px(obs.topLeft), tr: px(obs.topRight), br: px(obs.bottomRight), bl: px(obs.bottomLeft))
                    let side = hypot(raw.bl.x - raw.tl.x, raw.bl.y - raw.tl.y)
                    let quad = raw.padded(x: side * 0.1, y: side * 0.3).clamped(width: W, height: H)
                    if rect.width >= 4, rect.height >= 4 {
                        result.append((WordBox(text: word, pixelRect: rect, quad: quad), cand.confidence))
                    }
                }
                i = j
            }
        }

        // Remove duplicates: Vision sometimes reports the same word twice with
        // almost the same box. Keep the more confident one.
        var kept: [WordBox] = []
        for item in result.sorted(by: { $0.confidence > $1.confidence }) {
            if kept.contains(where: { iou($0.pixelRect, item.word.pixelRect) > 0.5 }) { continue }
            kept.append(item.word)
        }
        return kept
    }

    static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull else { return 0 }
        let i = inter.width * inter.height
        let u = a.width * a.height + b.width * b.height - i
        return u > 0 ? i / u : 0
    }

    // MARK: - 2. Suggest cuts inside a word

    /// Returns n-1 cut positions as fractions (0–1) of the word's width.
    /// 1) Separate ink from background (cleanest of 8 colour channels, Otsu threshold).
    /// 2) Find runs of inky columns. If there are exactly n runs (after merging tiny gaps), cut in the gaps.
    /// 3) Otherwise (letters touching), start from even spacing and snap each cut to the
    ///    column with the least ink nearby.
    static func suggestCuts(_ word: CGImage, count n: Int) -> [CGFloat] {
        guard n > 1 else { return [] }
        let even = evenCuts(n)

        let scale = min(1.0, 120.0 / Double(word.height))
        let w = max(1, Int((Double(word.width) * scale).rounded()))
        let h = max(1, Int((Double(word.height) * scale).rounded()))
        guard w >= n * 2, let rgb = rgbPixels(of: word, width: w, height: h),
              let mask = bestMask(rgb, w, h) else { return even }

        // ink per column
        var col = [Int](repeating: 0, count: w)
        for y in 0..<h {
            let row = y * w
            for x in 0..<w where mask[row + x] { col[x] += 1 }
        }

        // runs of inky columns
        let minInk = max(1, h / 40)
        var runs: [(Int, Int)] = []
        var start: Int? = nil
        for x in 0..<w {
            let on = col[x] >= minInk
            if on, start == nil { start = x }
            if !on, let s = start { runs.append((s, x - 1)); start = nil }
        }
        if let s = start { runs.append((s, w - 1)) }
        runs = runs.filter { $0.1 - $0.0 + 1 >= max(1, h / 30) }   // drop specks

        // too many runs (broken strokes): merge the closest pairs
        while runs.count > n {
            let gaps = (0..<(runs.count - 1)).map { runs[$0 + 1].0 - runs[$0].1 }
            guard let i = gaps.indices.min(by: { gaps[$0] < gaps[$1] }) else { break }
            runs[i] = (runs[i].0, runs[i + 1].1)
            runs.remove(at: i + 1)
        }
        if runs.count == n {
            return (0..<(n - 1)).map { CGFloat(runs[$0].1 + runs[$0 + 1].0) / 2 / CGFloat(w) }
        }

        // letters touching: snap even cuts to the thinnest column nearby
        let letterW = Double(w) / Double(n)
        var cuts: [CGFloat] = []
        var prev = 0
        for k in 1..<n {
            let center = Int(Double(k) * letterW)
            let lo = max(prev + 1, center - Int(letterW * 0.5))
            let hi = min(w - 1, center + Int(letterW * 0.5))
            var bestX = min(max(center, lo), max(lo, hi))
            if lo <= hi {
                var bestScore = Int.max
                for x in lo...hi {
                    let score = col[x] * 1000 + abs(x - center)   // least ink, then closest to even spot
                    if score < bestScore { bestScore = score; bestX = x }
                }
            }
            cuts.append(CGFloat(bestX) / CGFloat(w))
            prev = bestX
        }
        return cuts
    }

    static func evenCuts(_ n: Int) -> [CGFloat] {
        n > 1 ? (1..<n).map { CGFloat($0) / CGFloat(n) } : []
    }

    // MARK: - 3. Cut

    /// One image per letter (nil if a slice is too thin). Keeps the full word height,
    /// so letters from the same word share a baseline in the collage.
    static func slice(_ word: CGImage, cuts: [CGFloat]) -> [CGImage?] {
        let w = CGFloat(word.width), h = CGFloat(word.height)
        let edges: [CGFloat] = [0] + cuts + [1]
        return (0..<(edges.count - 1)).map { i in
            let x0 = (edges[i] * w).rounded(), x1 = (edges[i + 1] * w).rounded()
            guard x1 - x0 >= 2 else { return nil }
            return word.cropping(to: CGRect(x: x0, y: 0, width: x1 - x0, height: h))
        }
    }

    // MARK: - Colour

    /// The letter's ink colour (average over its ink pixels), r/g/b in 0–1. Runs on the phone, no AI.
    static func inkColor(_ image: CGImage) -> (r: Double, g: Double, b: Double)? {
        let scale = min(1.0, 80.0 / Double(max(image.width, image.height, 1)))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        guard w >= 4, h >= 4, let rgb = rgbPixels(of: image, width: w, height: h),
              let mask = bestMask(rgb, w, h) else { return nil }
        var samples: [(Double, Double, Double)] = []
        for i in 0..<(w * h) where mask[i] {
            samples.append((Double(rgb[i * 4]), Double(rgb[i * 4 + 1]), Double(rgb[i * 4 + 2])))
        }
        return robustMean(samples)
    }

    /// Ink colours for several letters of one word, using the WHOLE word to tell ink from background
    /// (more background to compare with than a single tight letter crop, so fewer mix-ups).
    /// spans: each letter's start/end along the word, 0–1 (down its height when vertical).
    static func inkColors(_ image: CGImage, spans: [(CGFloat, CGFloat)], vertical: Bool) -> [(r: Double, g: Double, b: Double)?] {
        let scale = min(1.0, 160.0 / Double(max(image.width, image.height, 1)))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        guard w >= 4, h >= 4, let rgb = rgbPixels(of: image, width: w, height: h),
              let mask = bestMask(rgb, w, h) else { return spans.map { _ in nil } }
        let length = CGFloat(vertical ? h : w)
        return spans.map { span in
            let a = Int((span.0 * length).rounded(.down)), b = Int((span.1 * length).rounded(.up))
            var samples: [(Double, Double, Double)] = []
            for y in 0..<h {
                for x in 0..<w {
                    let t = vertical ? y : x
                    guard t >= a, t < b else { continue }
                    let i = y * w + x
                    guard mask[i] else { continue }
                    samples.append((Double(rgb[i * 4]), Double(rgb[i * 4 + 1]), Double(rgb[i * 4 + 2])))
                }
            }
            return robustMean(samples)
        }
    }

    /// Average colour of ink pixels, leaving out the brightest and darkest 20%
    /// (glare and shadow), so the letter's own colour counts most. Values 0–255 in, 0–1 out.
    private static func robustMean(_ px: [(Double, Double, Double)]) -> (r: Double, g: Double, b: Double)? {
        guard !px.isEmpty else { return nil }
        let sorted = px.sorted { ($0.0 * 0.3 + $0.1 * 0.59 + $0.2 * 0.11) < ($1.0 * 0.3 + $1.1 * 0.59 + $1.2 * 0.11) }
        let cut = sorted.count >= 10 ? sorted.count / 5 : 0
        let middle = sorted[cut..<(sorted.count - cut)]
        var r = 0.0, g = 0.0, b = 0.0
        for p in middle { r += p.0; g += p.1; b += p.2 }
        let n = Double(middle.count)
        return (r / n / 255, g / n / 255, b / n / 255)
    }

    // MARK: - Image helpers (same ideas as photo_letters.py)

    /// Tries 8 colour channels and returns the ink mask with the strongest ink/background contrast.
    private static func bestMask(_ rgb: [UInt8], _ w: Int, _ h: Int) -> [Bool]? {
        let n = w * h
        var best: (mask: [Bool], score: Double)? = nil
        for k in 0..<8 {
            let ch = channel(k, rgb, count: n)
            var hist = [Int](repeating: 0, count: 256)
            for v in ch { hist[Int(v)] += 1 }
            let t = otsu(hist, total: n)
            var mask = ch.map { Int($0) > t }

            // background = whichever side dominates the border
            var on = 0
            for x in 0..<w { if mask[x] { on += 1 }; if mask[(h - 1) * w + x] { on += 1 } }
            for y in 0..<h { if mask[y * w] { on += 1 }; if mask[y * w + w - 1] { on += 1 } }
            if Double(on) / Double(2 * (w + h)) > 0.5 { mask = mask.map { !$0 } }

            var inkSum = 0.0, inkN = 0.0, bgSum = 0.0, bgN = 0.0
            for i in 0..<n {
                if mask[i] { inkSum += Double(ch[i]); inkN += 1 } else { bgSum += Double(ch[i]); bgN += 1 }
            }
            guard inkN > 0, bgN > 0 else { continue }
            let score = abs(inkSum / inkN - bgSum / bgN)
            if score > (best?.score ?? -1) { best = (mask, score) }
        }
        return best?.mask
    }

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

    private static func otsu(_ hist: [Int], total: Int) -> Int {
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
}

// MARK: - Quad (a four-cornered frame, in image pixels, origin top-left)

nonisolated struct Quad: Sendable, Equatable {
    var tl: CGPoint
    var tr: CGPoint
    var br: CGPoint
    var bl: CGPoint

    var points: [CGPoint] { [tl, tr, br, bl] }

    init(tl: CGPoint, tr: CGPoint, br: CGPoint, bl: CGPoint) {
        self.tl = tl; self.tr = tr; self.br = br; self.bl = bl
    }

    init(rect r: CGRect) {
        self.init(tl: CGPoint(x: r.minX, y: r.minY), tr: CGPoint(x: r.maxX, y: r.minY),
                  br: CGPoint(x: r.maxX, y: r.maxY), bl: CGPoint(x: r.minX, y: r.maxY))
    }

    subscript(i: Int) -> CGPoint {
        get { [tl, tr, br, bl][i] }
        set {
            switch i {
            case 0: tl = newValue
            case 1: tr = newValue
            case 2: br = newValue
            default: bl = newValue
            }
        }
    }

    var boundingRect: CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    var area: CGFloat { boundingRect.width * boundingRect.height }

    /// The point at (u, v), both 0–1, across the quad (u along the top edge, v down the side).
    func point(u: CGFloat, v: CGFloat) -> CGPoint {
        let top = CGPoint(x: tl.x + (tr.x - tl.x) * u, y: tl.y + (tr.y - tl.y) * u)
        let bottom = CGPoint(x: bl.x + (br.x - bl.x) * u, y: bl.y + (br.y - bl.y) * u)
        return CGPoint(x: top.x + (bottom.x - top.x) * v, y: top.y + (bottom.y - top.y) * v)
    }

    /// Grown outward along its own edges (so a tilted quad stays tilted).
    func padded(x px: CGFloat, y py: CGFloat) -> Quad {
        func unit(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            let dx = b.x - a.x, dy = b.y - a.y, len = max(hypot(dx, dy), 0.0001)
            return CGPoint(x: dx / len, y: dy / len)
        }
        let u = unit(tl, tr), v = unit(tl, bl)
        func move(_ p: CGPoint, _ su: CGFloat, _ sv: CGFloat) -> CGPoint {
            CGPoint(x: p.x + u.x * su * px + v.x * sv * py, y: p.y + u.y * su * px + v.y * sv * py)
        }
        return Quad(tl: move(tl, -1, -1), tr: move(tr, 1, -1), br: move(br, 1, 1), bl: move(bl, -1, 1))
    }

    func clamped(width w: CGFloat, height h: CGFloat) -> Quad {
        func c(_ p: CGPoint) -> CGPoint { CGPoint(x: min(max(p.x, 0), w), y: min(max(p.y, 0), h)) }
        return Quad(tl: c(tl), tr: c(tr), br: c(br), bl: c(bl))
    }

    func contains(_ p: CGPoint) -> Bool {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path.contains(p)
    }
}

// MARK: - Frame → straighten → read

extension WordSplitter {

    /// Cuts the framed area out of the photo and pulls it straight (perspective correction),
    /// so tilted or angled text comes out as a flat, horizontal strip.
    nonisolated static func straighten(_ image: CGImage, quad q: Quad) -> CGImage? {
        let h = CGFloat(image.height)
        func ci(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: h - p.y) }   // Core Image: origin bottom-left
        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = CIImage(cgImage: image)
        filter.topLeft = ci(q.tl)
        filter.topRight = ci(q.tr)
        filter.bottomRight = ci(q.br)
        filter.bottomLeft = ci(q.bl)
        guard let out = filter.outputImage, !out.extent.isInfinite, out.extent.width >= 4, out.extent.height >= 4
        else { return nil }
        return CIContext().createCGImage(out, from: out.extent.integral)
    }

    /// Everything Vision (accurate) reads in an image, in reading order, words joined by spaces.
    nonisolated static func readText(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        let lines = (request.results ?? [])
            .sorted {
                abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.15
                    ? $0.boundingBox.midY > $1.boundingBox.midY      // top first (Vision's y goes up)
                    : $0.boundingBox.minX < $1.boundingBox.minX
            }
            .compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// The image turned a quarter turn.
    nonisolated static func rotated(_ image: CGImage, clockwise: Bool) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if clockwise {
            ctx.translateBy(x: 0, y: CGFloat(w))
            ctx.rotate(by: -.pi / 2)
        } else {
            ctx.translateBy(x: CGFloat(h), y: 0)
            ctx.rotate(by: .pi / 2)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}
