import Foundation
import SwiftData
import CoreGraphics

/// The original photo (sign, package, receipt) that letters were cut from.
/// Created when the first letters of a photo are saved. Deleting it deletes its letters too.
@Model
final class SourcePhoto {
    @Attribute(.externalStorage) var imageData: Data   // JPEG, long side ≤ 2048 px
    var createdAt: Date
    var latitude: Double?
    var longitude: Double?
    var placeName: String?
    var note: String?                                  // the user's own note

    @Relationship(deleteRule: .cascade, inverse: \Glyph.photo)
    var glyphs: [Glyph] = []

    init(imageData: Data, latitude: Double? = nil, longitude: Double? = nil, placeName: String? = nil) {
        self.imageData = imageData
        self.createdAt = .now
        self.latitude = latitude
        self.longitude = longitude
        self.placeName = placeName
    }

    /// Letters in reading order (top to bottom, left to right).
    var lettersInOrder: [Glyph] {
        glyphs.sorted {
            let a = $0.box ?? .zero, b = $1.box ?? .zero
            if abs(a.midY - b.midY) > max(a.height, b.height) * 0.5 { return a.midY < b.midY }
            return a.minX < b.minX
        }
    }
}
