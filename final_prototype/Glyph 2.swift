import Foundation
import SwiftData

/// One collected letter, saved permanently with SwiftData.
@Model
final class Glyph {
    var character: String                          // "A", "a", "7"…
    @Attribute(.externalStorage) var imageData: Data   // PNG crop, stored outside the database file
    var createdAt: Date
    var sourceWord: String?                        // the word it was cut from, e.g. "COFFEE"

    init(character: String, imageData: Data, sourceWord: String? = nil) {
        self.character = character
        self.imageData = imageData
        self.createdAt = .now
        self.sourceWord = sourceWord
    }

    /// Which A–Z shelf it goes on: letters by uppercase, digits under "0–9", anything else under "#".
    var shelf: String {
        guard let first = character.first else { return "#" }
        if first.isNumber { return "0–9" }
        let up = String(first).uppercased()
        return ("A"..."Z").contains(up) && up.count == 1 ? up : "#"
    }
}
