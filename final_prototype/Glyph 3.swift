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
    static let styles = ["serif", "sans-serif", "script", "display"]
    static let makes = ["hand-painted", "neon", "printed", "metal", "carved", "vinyl"]

    /// "hand-painted" -> "Hand-painted"
    static func label(_ tag: String) -> String {
        tag.prefix(1).uppercased() + tag.dropFirst()
    }
}
