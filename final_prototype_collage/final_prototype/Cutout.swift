//  Cutout.swift
//  EXPERIMENT (cutout): once a letter has a vector, its photo crop is also cut out along the
//  vector's outline (transparent outside the letter), so Make gets sticker-like crops.
//
//  Nothing is saved to the database: the cutout is made from the crop + vector when needed and
//  kept in memory, so turning this off (or deleting it) leaves your letters exactly as before.
//
//  To turn it off: set `isEnabled = false`.
//  To remove it completely: delete this file, and delete the lines marked "EXPERIMENT (cutout)"
//  in MakeView.swift and LibraryView.swift (or put back the backup copies of those two files).

import SwiftUI
import UIKit
import SwiftData

enum Cutout {

    static let isEnabled = true

    private static let cache = NSCache<NSString, UIImage>()

    /// The letter's crop, cut along its vector outline and trimmed to the letter. nil if it has no vector yet.
    static func image(for glyph: Glyph) -> UIImage? {
        guard isEnabled, let v = glyph.vector, v.shape.width > 0, v.shape.height > 0 else { return nil }
        // the key changes whenever the vector is edited, so the cutout follows it
        let key = "\(glyph.persistentModelID.hashValue)-\(glyph.vectorData?.hashValue ?? 0)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let crop = UIImage(data: glyph.imageData), let made = make(crop: crop, shape: v.shape) else { return nil }
        cache.setObject(made, forKey: key)
        return made
    }

    /// PNG of the cutout (for Export).
    static func pngData(for glyph: Glyph) -> Data? {
        image(for: glyph)?.pngData()
    }

    /// Cut `crop` along `shape`. The shape's sourceBox says where the letter sits in the crop (0–1).
    static func make(crop: UIImage, shape: VectorShape) -> UIImage? {
        let w = crop.size.width, h = crop.size.height
        let b = shape.sourceBox
        let box = CGRect(x: b.minX * w, y: b.minY * h, width: b.width * w, height: b.height * h)
        guard box.width >= 2, box.height >= 2 else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = crop.scale
        format.opaque = false   // keep the outside transparent
        return UIGraphicsImageRenderer(size: box.size, format: format).image { ctx in
            let outline = Vectorizer.path(for: shape, in: CGRect(origin: .zero, size: box.size))
            ctx.cgContext.addPath(outline.cgPath)
            ctx.cgContext.clip(using: .evenOdd)   // holes (the inside of A, O…) stay open
            crop.draw(in: CGRect(x: -box.minX, y: -box.minY, width: w, height: h))
        }
    }
}
