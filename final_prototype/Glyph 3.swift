import Foundation
import SwiftData
import CoreGraphics

/// One collected letter, saved permanently with SwiftData.
/// Each letter keeps three things: the original photo (`photo`, with `box` marking where the
/// letter sits on it), the cropped letter (`imageData`) and, once made, its vector (`vectorData`).
@Model
final class Glyph {
    var character: String                          // "A", "a", "7"…
    @Attribute(.externalStorage) var imageData: Data   // PNG crop, stored outside the database file
    var createdAt: Date
    var sourceWord: String?                        // the word it was cut from, e.g. "COFFEE"
    var latitude: Double?                          // where the photo was taken (nil = unknown)
    var longitude: Double?
    var placeName: String?                         // e.g. "123 Smith St, Brooklyn"
    var vectorData: Data?                          // saved VectorLetter (JSON), nil = not vectorized yet

    var photo: SourcePhoto?                        // the original photo (nil for letters saved before this existed)
    var boxX: Double?                              // where the letter sits on the photo, 0–1
    var boxY: Double?
    var boxW: Double?
    var boxH: Double?

    var styleTag: String?                          // "serif", "script"… (LetterTags.styles), from the AI
    var makeTag: String?                           // "hand-painted", "neon"… (LetterTags.makes)
    var shopType: String?                          // "bagel shop"

    var inkColorHex: String?                       // the letter's colour in the photo, e.g. "#B0484C"
    var colorName: String?                         // "red", "blue"… for the Colors tab: the vector's colour once
                                                   // made (the user's choice), before that a guess from the photo
    var note: String?                              // the user's own note
    var styleChecked: Bool?                        // the AI has looked at it (even if it gave no answer)

    /// The letter's vector outline + color, made in the vector editor.
    var vector: VectorLetter? {
        get { vectorData.flatMap { try? JSONDecoder().decode(VectorLetter.self, from: $0) } }
        set { vectorData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    /// Where the letter sits on its photo (0–1 of the photo's width / height).
    var box: CGRect? {
        get {
            guard let boxX, let boxY, let boxW, let boxH else { return nil }
            return CGRect(x: boxX, y: boxY, width: boxW, height: boxH)
        }
        set {
            boxX = newValue.map { Double($0.minX) }
            boxY = newValue.map { Double($0.minY) }
            boxW = newValue.map { Double($0.width) }
            boxH = newValue.map { Double($0.height) }
        }
    }

    init(character: String, imageData: Data, sourceWord: String? = nil,
         latitude: Double? = nil, longitude: Double? = nil, placeName: String? = nil) {
        self.character = character
        self.imageData = imageData
        self.createdAt = .now
        self.sourceWord = sourceWord
        self.latitude = latitude
        self.longitude = longitude
        self.placeName = placeName
    }

    /// Style tags for Shelf filters, e.g. ["hand-painted", "serif"].
    var tags: [String] { [makeTag, styleTag].compactMap { $0 } }

    /// One line for the detail page, e.g. "Hand-painted serif · bagel shop". nil = not described yet.
    var styleLine: String? {
        let look = [makeTag, styleTag].compactMap { $0 }.joined(separator: " ")
        let parts = [look.isEmpty ? nil : LetterTags.label(look), shopType].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Which A–Z shelf it goes on: letters by uppercase, digits under "0–9", anything else under "#".
    var shelf: String {
        guard let first = character.first else { return "#" }
        if first.isNumber { return "0–9" }
        let up = String(first).uppercased()
        return ("A"..."Z").contains(up) && up.count == 1 ? up : "#"
    }
}

// MARK: - Style tags

/// The fixed vocabulary for style tags, so filters stay tidy.
nonisolated enum LetterTags {
    /// Type families (the Styles tab).
    static let styles = ["serif", "sans-serif", "slab-serif", "script", "monospace", "blackletter", "display"]
    static let makes = ["hand-painted", "neon", "printed", "metal", "carved", "vinyl"]

    /// "hand-painted" -> "Hand-painted"
    static func label(_ tag: String) -> String {
        tag.prefix(1).uppercased() + tag.dropFirst()
    }
}

// MARK: - Colour names

/// Colour families for the Shelf's colour filter. Worked out on the phone from the letter's pixels.
nonisolated enum LetterColors {
    /// Name and a swatch to draw, in display order.
    static let names: [(name: String, hex: String)] = [
        ("red", "#C8473F"), ("orange", "#E07B2E"), ("yellow", "#E8C33A"), ("green", "#4F8A4B"),
        ("blue", "#3B5BA8"), ("purple", "#7A4FA0"), ("pink", "#E58BB0"), ("brown", "#7A5232"),
        ("black", "#1C1B19"), ("grey", "#9A968F"), ("white", "#F7F5F0")
    ]

    static func swatch(_ name: String) -> String { names.first { $0.name == name }?.hex ?? "#9A968F" }

    /// r, g, b in 0–1 → a colour family.
    static func name(r: Double, g: Double, b: Double) -> String {
        let mx = max(r, g, b), mn = min(r, g, b)
        let v = mx, s = mx == 0 ? 0 : (mx - mn) / mx
        if v < 0.22 { return "black" }
        if s < 0.18 { return v > 0.8 ? "white" : "grey" }
        var h: Double
        let d = mx - mn
        if mx == r { h = (g - b) / d } else if mx == g { h = 2 + (b - r) / d } else { h = 4 + (r - g) / d }
        h *= 60
        if h < 0 { h += 360 }
        if (h < 45 || h >= 345) && v < 0.55 && s > 0.3 { return "brown" }
        switch h {
        case ..<15, 345...: return "red"
        case 15..<42: return "orange"
        case 42..<68: return "yellow"
        case 68..<170: return "green"
        case 170..<255: return "blue"
        case 255..<290: return "purple"
        default: return "pink"
        }
    }

    /// "#B0484C" → a colour family.
    static func name(hex: String) -> String? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt64(s, radix: 16) else { return nil }
        return name(r: Double((v >> 16) & 0xFF) / 255, g: Double((v >> 8) & 0xFF) / 255, b: Double(v & 0xFF) / 255)
    }

    static func hex(r: Double, g: Double, b: Double) -> String {
        func byte(_ x: Double) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}
