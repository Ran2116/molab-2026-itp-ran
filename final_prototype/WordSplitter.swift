import UIKit
import Vision

/// One word Vision's ACCURATE path found.
nonisolated struct WordBox: Sendable, Identifiable {
    let id = UUID()
    var text: String
    let pixelRect: CGRect   // padded word area in image pixels (origin top-left)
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
                   let b = try? cand.boundingBox(for: i..<j)?.boundingBox {
                    var rect = CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H)
                    // Vision's boxes often cut off descenders (the tail of y, g, p) and tall tops,
                    // so leave more room above and below than at the sides
                    let padX = rect.height * 0.1
                    let padY = rect.height * 0.3
                    rect = rect.insetBy(dx: -padX, dy: -padY).intersection(full).integral
                    if rect.width >= 4, rect.height >= 4 {
                        result.append((WordBox(text: word, pixelRect: rect), cand.confidence))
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
