import SwiftUI
import SwiftData
import Observation

// MARK: - App navigation

/// Three tabs: collect → keep → make. Collect comes first, so a new user starts by collecting,
/// not at an empty shelf. The map lives inside the Shelf.
enum AppTab: Hashable {
    case collect, shelf, make
}

/// Pages that can be pushed inside a tab. The Shelf's views (letters, map…) use the same pages,
/// so a letter looks and behaves the same wherever you open it from.
enum Route: Hashable {
    case letter(String, tag: String? = nil)   // one letter's page, optionally only one style tag ("serif", "neon")
    case glyph(PersistentIdentifier)             // one collected letter
    case photo(PersistentIdentifier)             // one original photo
    case vector(PersistentIdentifier)            // vector editor for one letter
    case vectorQueue([PersistentIdentifier])     // vector editor, letter after letter
}

/// Shared app state. Every move stays inside the current tab; nothing jumps between tabs
/// except finishing a collection, which lands on the Shelf.
@Observable
final class AppRouter {
    var tab: AppTab = .collect
    var justCollected: Set<PersistentIdentifier> = []   // outlined on the Shelf after collecting
    var shelfReset = 0                            // bumped to send the Shelf back to Letters · All, at the top
    var toast: String?

    /// Shows a message for a moment, then hides it.
    func showToast(_ text: String) {
        toast = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            if self.toast == text { self.toast = nil }
        }
    }

    /// Done collecting: show the new letters on the Shelf.
    func finishCollecting(_ ids: [PersistentIdentifier]) {
        showShelf(highlighting: ids)
        if !ids.isEmpty {
            showToast("\(ids.count) letter\(ids.count == 1 ? "" : "s") added to your Shelf")
        }
    }

    /// Go to the Shelf, Letters · All, from the top, with these letters outlined for a few seconds.
    func showShelf(highlighting ids: [PersistentIdentifier]) {
        tab = .shelf
        shelfReset += 1
        justCollected = Set(ids)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            if self.justCollected == Set(ids) { self.justCollected = [] }
        }
    }
}

// MARK: - Letters handed from the split sheet to the collect flow

struct CollectedLetter: Identifiable {
    let id = UUID()
    var character: String
    let pngData: Data
    var x0: CGFloat = 0   // left / right edge inside the word, 0–1
    var x1: CGFloat = 1
}

// MARK: - Camera

/// Camera wrapper. Needs NSCameraUsageDescription ("Privacy - Camera Usage Description") in Info.
struct CameraSheet: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraSheet
        init(_ parent: CameraSheet) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onImage(img) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
