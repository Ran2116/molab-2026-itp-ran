import UIKit
import Vision
 
/// One cut-out character. Sendable so it can come back from a background task.
nonisolated struct RawLetter: Sendable, Identifiable {
    let id = UUID()
    let character: String       // e.g. "A"
    let normalizedBox: CGRect   // Vision coordinates: 0–1, origin at BOTTOM-left
    let pngData: Data           // the cropped letter, ready to save into SwiftData
 
    /// Kept so CaptureTestView still compiles (every letter now comes from the precise split).
    var usedTightBox: Bool { true }
}
 
/// Swift port of photo_letters.py:
/// 1. Apple Vision finds text lines (same engine ocrmac uses on the Mac).
/// 2. Keep confident lines with ≥ 2 letters that are at least `mainTextRatio` as tall as the tallest line.
/// 3. Inside each line, try several colour channels (brightness, saturation, R, G, B, green/red/blue-ness),
///    threshold with Otsu, find connected shapes, clean them up, and keep the first channel that gives
///    exactly one shape per character.
/// 4. Sanity check (narrow letters get narrow boxes), then crop each letter with a few pixels of padding.
/// Lines that can't be split cleanly are skipped (like _unmatched_words in the Python script).
nonisolated enum LetterExtractor {
 
    static func extract(from uiImage: UIImage,
                        minConfidence: Float = 0.3,
                        mainTextRatio: CGFloat = 0,
                        padding: Int = 4) async throws -> [RawLetter] {
        guard let cgImage = uiImage.normalizedUp().cgImage else { return [] }
        return try await Task.detached(priority: .userInitiated) {
            try extractSync(cgImage, minConfidence: minConfidence, mainTextRatio: mainTextRatio, padding: padding)
        }.value
    }
 
    static func extractSync(_ cgImage: CGImage, minConfidence: Float, mainTextRatio: CGFloat, padding: Int) throws -> [RawLetter] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: cgImage, orientation: .up).perform([request])
 
        let W = CGFloat(cgImage.width), H = CGFloat(cgImage.height)
        let full = CGRect(x: 0, y: 0, width: W, height: H)
 
        // Lines in pixel coordinates (origin top-left), filtered like MIN_CONF / MIN_LETTERS
        let lines: [(text: String, rect: CGRect)] = (request.results ?? []).compactMap { obs in
            guard let c = obs.topCandidates(1).first,
                  c.confidence >= minConfidence,
                  c.string.filter(\.isLetter).count >= 2 else { return nil }
            let b = obs.boundingBox
            let rect = CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H)
                .integral.intersection(full)
            return (c.string, rect)
        }
        guard let tallest = lines.map(\.rect.height).max(), tallest > 0 else { return [] }
 
        var letters: [RawLetter] = []
 
        for line in lines {
            let lineRect = line.rect
            guard lineRect.height / tallest >= mainTextRatio,   // only the main sign text
                  lineRect.width >= 4, lineRect.height >= 4,
                  let lineImage = cgImage.cropping(to: lineRect) else { continue }
 
            let chars = Array(line.text.filter { !$0.isWhitespace })
            guard let boxes = splitLetters(lineImage, count: chars.count),
                  shapesMakeSense(chars, boxes) else { continue }   // "could not split"
 
            for (ch, b) in zip(chars, boxes) where ch.isLetter || ch.isNumber {
                // padded crop, clamped to the line (same as PAD in the Python script)
                let padded = CGRect(x: lineRect.minX + CGFloat(b.x0 - padding),
                                    y: lineRect.minY + CGFloat(b.y0 - padding),
                                    width: CGFloat(b.w + 2 * padding),
                                    height: CGFloat(b.h + 2 * padding))
                    .intersection(lineRect).integral
                guard let piece = cgImage.cropping(to: padded),
                      let png = UIImage(cgImage: piece).pngData() else { continue }
 
                // tight box for drawing the overlay, converted to Vision coordinates
                let tight = CGRect(x: lineRect.minX + CGFloat(b.x0), y: lineRect.minY + CGFloat(b.y0),
                                   width: CGFloat(b.w), height: CGFloat(b.h))
                let norm = CGRect(x: tight.minX / W, y: 1 - tight.maxY / H,
                                  width: tight.width / W, height: tight.height / H)
 
                letters.append(RawLetter(character: String(ch), normalizedBox: norm, pngData: png))
            }
        }
        return letters
    }
 
    // MARK: - split_letters
 
    /// Box in pixels inside the line crop. x1 / y1 are exclusive (like Python slices).
    struct PixelBox {
        var x0, y0, x1, y1: Int
        var w: Int { x1 - x0 }
        var h: Int { y1 - y0 }
        func union(_ o: PixelBox) -> PixelBox {
            PixelBox(x0: min(x0, o.x0), y0: min(y0, o.y0), x1: max(x1, o.x1), y1: max(y1, o.y1))
        }
    }
 
    /// Tries several colour channels; keeps the first that gives exactly one shape per character.
    private static func splitLetters(_ lineImage: CGImage, count n: Int) -> [PixelBox]? {
        guard n > 0, let p = rgbPixels(of: lineImage) else { return nil }
        let w = p.w, h = p.h, count = w * h
 
        for k in 0..<8 {
            let ch = channel(k, p.rgb, count: count)
 
            var hist = [Int](repeating: 0, count: 256)
            for v in ch { hist[Int(v)] += 1 }
            let t = otsu(hist, total: count)
            var mask = ch.map { Int($0) > t }
 
            // background = whichever side dominates the border
            var on = 0
            for x in 0..<w { if mask[x] { on += 1 }; if mask[(h - 1) * w + x] { on += 1 } }
            for y in 0..<h { if mask[y * w] { on += 1 }; if mask[y * w + w - 1] { on += 1 } }
            if Double(on) / Double(2 * (w + h)) > 0.5 { mask = mask.map { !$0 } }
 
            mask = opening(mask, w, h, iterations: 2)   // remove texture specks
 
            if let boxes = letterBoxes(mask, w, h, count: n) { return boxes }
        }
        return nil
    }
 
    private static func rgbPixels(of image: CGImage) -> (rgb: [UInt8], w: Int, h: Int)? {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (data, w, h) : nil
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
 
    // MARK: - binary_opening (3×3 cross, like scipy's default)
 
    private static func opening(_ m: [Bool], _ w: Int, _ h: Int, iterations: Int) -> [Bool] {
        var r = m
        for _ in 0..<iterations { r = erode(r, w, h) }
        for _ in 0..<iterations { r = dilate(r, w, h) }
        return r
    }
 
    private static func erode(_ m: [Bool], _ w: Int, _ h: Int) -> [Bool] {
        var out = [Bool](repeating: false, count: m.count)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard m[i] else { continue }
                out[i] = x > 0 && m[i - 1] && x < w - 1 && m[i + 1]
                      && y > 0 && m[i - w] && y < h - 1 && m[i + w]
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
 
    // MARK: - ndimage.label + find_objects (4-connected)
 
    private static func components(_ m: [Bool], _ w: Int, _ h: Int) -> [PixelBox] {
        var seen = [Bool](repeating: false, count: m.count)
        var boxes: [PixelBox] = []
        var stack: [Int] = []
        for start in 0..<m.count where m[start] && !seen[start] {
            seen[start] = true
            stack.append(start)
            var b = PixelBox(x0: w, y0: h, x1: 0, y1: 0)
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                b.x0 = min(b.x0, x); b.y0 = min(b.y0, y)
                b.x1 = max(b.x1, x + 1); b.y1 = max(b.y1, y + 1)
                if x > 0, m[i - 1], !seen[i - 1] { seen[i - 1] = true; stack.append(i - 1) }
                if x < w - 1, m[i + 1], !seen[i + 1] { seen[i + 1] = true; stack.append(i + 1) }
                if y > 0, m[i - w], !seen[i - w] { seen[i - w] = true; stack.append(i - w) }
                if y < h - 1, m[i + w], !seen[i + w] { seen[i + w] = true; stack.append(i + w) }
            }
            boxes.append(b)
        }
        return boxes
    }
 
    // MARK: - letter_boxes
 
    private static func letterBoxes(_ mask: [Bool], _ w: Int, _ h: Int, count n: Int) -> [PixelBox]? {
        var boxes: [PixelBox] = []
        for b in components(mask, w, h) {
            let bh = Double(b.h), bw = Double(b.w)
            if bh > Double(h) * 0.95 && bw > Double(w) * 0.5 { continue }    // background / sign frame
            if (b.x0 == 0 || b.x1 == w) && bw < bh * 0.25 { continue }        // pole / edge cut off at the side
            if bw < bh * 0.08 { continue }                                     // hair-thin vertical line
            boxes.append(b)
        }
        guard let tallest = boxes.map(\.h).max() else { return nil }
 
        // main shapes = tall ones; small ones only kept if on top of a main one (accents, i-dots)
        var main = boxes.filter { Double($0.h) >= Double(tallest) * 0.4 }
        let small = boxes.filter { Double($0.h) < Double(tallest) * 0.4 }
        for s in small {
            for k in main.indices {
                let m = main[k]
                let hOverlap = Double(min(m.x1, s.x1) - max(m.x0, s.x0)) > 0.5 * Double(s.w)
                let vClose = s.y0 <= m.y1 && Double(s.y1) >= Double(m.y0) - 0.5 * Double(m.h)
                if hOverlap && vClose { main[k] = m.union(s); break }
            }
        }
 
        // merge pieces that sit above each other (broken strokes)
        main.sort { $0.x0 < $1.x0 }
        var merged = [main[0]]
        for b in main.dropFirst() {
            let m = merged[merged.count - 1]
            let overlap = min(m.x1, b.x1) - max(m.x0, b.x0)
            if Double(overlap) > 0.5 * Double(min(m.w, b.w)) {
                merged[merged.count - 1] = m.union(b)
            } else {
                merged.append(b)
            }
        }
 
        // too many pieces: merge the pair with the smallest gap until counts match
        while merged.count > n {
            let gaps = (0..<(merged.count - 1)).map { merged[$0 + 1].x0 - merged[$0].x1 }
            guard let i = gaps.indices.min(by: { gaps[$0] < gaps[$1] }) else { return nil }
            if Double(gaps[i]) > Double(tallest) * 0.1 { return nil }   // clearly separate -> wrong channel
            let b = merged.remove(at: i + 1)
            merged[i] = merged[i].union(b)
        }
 
        // too few pieces: letters touching -> cut the widest piece at its thinnest column
        for _ in 0..<3 {
            if merged.count >= n { break }
            guard let i = merged.indices.max(by: { merged[$0].w < merged[$1].w }) else { break }
            let box = merged[i]
            var ink = [Int](repeating: 0, count: box.w)
            for y in box.y0..<box.y1 {
                for x in box.x0..<box.x1 where mask[y * w + x] { ink[x - box.x0] += 1 }
            }
            let lo = Int(Double(ink.count) * 0.3), hi = Int(Double(ink.count) * 0.7)
            if hi <= lo { break }
            guard let local = (lo..<hi).min(by: { ink[$0] < ink[$1] }) else { break }
            let cut = box.x0 + local
            merged.replaceSubrange(i...i, with: [
                PixelBox(x0: box.x0, y0: box.y0, x1: cut, y1: box.y1),
                PixelBox(x0: cut, y0: box.y0, x1: box.x1, y1: box.y1)
            ])
        }
 
        return merged.count == n ? merged : nil
    }
 
    // MARK: - shapes_make_sense
 
    private static let narrow = Set("iljIJ1!|ftr.,'")
 
    /// A narrow letter (i, l, t…) shouldn't get a wide box and vice versa. Catches off-by-one shifts.
    private static func shapesMakeSense(_ chars: [Character], _ boxes: [PixelBox]) -> Bool {
        let heights = boxes.map(\.h).sorted()
        guard !heights.isEmpty else { return false }
        let refH = Double(heights[heights.count / 2])
        guard refH > 0 else { return false }
        for (ch, b) in zip(chars, boxes) {
            let ratio = Double(b.w) / refH
            if !narrow.contains(ch) && ratio < 0.25 { return false }
            if narrow.contains(ch) && ratio > 0.8 { return false }
        }
        return true
    }
}
 
extension UIImage {
    /// Camera photos are often stored rotated with an orientation flag.
    /// Redraw so the pixels are upright (same job as ImageOps.exif_transpose in Python).
    nonisolated func normalizedUp() -> UIImage {
        if imageOrientation == .up { return self }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
