import SwiftUI
import PhotosUI
import SwiftData
import CoreLocation

/// A word the user tapped, ready to split.
struct SelectedWord: Identifiable {
    let id = UUID()
    let wordID: UUID
    let image: CGImage
    let text: String
    let rect: CGRect   // the word's box in photo pixels
}

/// Steps pushed inside the collect flow.
enum CollectStep: Hashable {
    case summary
    case vectors([PersistentIdentifier])
}

/// The Collect tab (the app opens here):
/// 1. Take or choose a photo → Vision (accurate) finds the words.
/// 2. Tap a word (on the photo or in the list) → drag the cut lines → save its letters.
/// 3. Summary: the letters from this photo → Make vectors, or Finish (back to the Shelf).
/// Every saved letter keeps the original photo and where it sits on it.
struct CollectFlowView: View {
    @State private var path: [CollectStep] = []
    @State private var photo: UIImage?
    @State private var cgPhoto: CGImage?
    @State private var backdrop: UIImage?          // small copy of the photo for the fog
    @State private var words: [WordBox] = []
    @State private var wordImages: [UUID: UIImage] = [:]
    @State private var doneIDs: Set<UUID> = []
    @State private var lastRemoved: (word: WordBox, index: Int, wasDone: Bool)?
    @State private var savedIDs: [PersistentIdentifier] = []   // letters saved from this photo
    @State private var sourcePhoto: SourcePhoto?   // made when the first letters are saved
    @State private var isReading = false
    @State private var pendingAI: Set<UUID> = []   // EXPERIMENT: words the AI is still reading
    @State private var showFullPhoto = false
    @State private var pendingOpen: WordBox?
    @State private var selectedWord: SelectedWord?
    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var photoLocation: CLLocation?
    @State private var photoPlace: String?
    @State private var loadID = UUID()
    @State private var aiStatus: String?           // dev-only line on the start page
    @State private var aiOK = false
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(AppRouter.self) private var router

    /// Name of the test image in Assets.xcassets.
    static let samplePhotoName = "SamplePhoto"

    private var allDone: Bool { !words.isEmpty && words.allSatisfy { doneIDs.contains($0.id) } }

    /// Words not split yet first, finished ones at the bottom.
    private var sortedWords: [WordBox] {
        words.filter { !doneIDs.contains($0.id) } + words.filter { doneIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let photo {
                    workView(photo)
                } else {
                    startView
                }
            }
            .background { MistBackground(photo: backdrop) }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                if photo != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        GlassIconButton(systemImage: "xmark", size: 36, label: "Close") { close() }
                    }
                }
            }
            .navigationDestination(for: CollectStep.self) { step in
                switch step {
                case .summary:
                    summaryView
                case .vectors(let ids):
                    VectorQueueView(ids: ids) { finish() }
                }
            }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    load(img, data: data)   // data keeps the photo's GPS info
                }
                pickerItem = nil
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraSheet { img in load(img) }
                .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showFullPhoto, onDismiss: {
            if let w = pendingOpen {
                pendingOpen = nil
                open(w)
            }
        }) {
            if let photo, let cg = cgPhoto {
                ZoomPhotoViewer(photo: photo, pixelSize: CGSize(width: cg.width, height: cg.height),
                                words: words, doneIDs: doneIDs) { word in
                    pendingOpen = word
                    showFullPhoto = false
                }
            }
        }
        .sheet(item: $selectedWord) { word in
            WordSplitSheet(word: word) { letters in saveLetters(letters, from: word) }
        }
        .sensoryFeedback(.success, trigger: allDone) { _, new in new }
    }

    // MARK: - 1. Pick a photo

    private var startView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Collect")
                .font(.serif(44))
                .foregroundStyle(Mist.ink)
            Text("Find letters on a sign, a package or a receipt.")
                .font(.system(size: 15))
                .foregroundStyle(Mist.muted)

            #if DEBUG
            // only in builds run from Xcode: is the AI reader reachable? (users never see this)
            if AIWordReader.isEnabled {
                Label(aiStatus ?? "Dev: checking AI reader…",
                      systemImage: aiStatus == nil ? "ellipsis" : (aiOK ? "checkmark.circle" : "bolt.slash"))
                    .font(.system(size: 12))
                    .foregroundStyle(Mist.muted)
                    .task {
                        aiOK = await AIWordReader.isReachable(force: true)
                        aiStatus = aiOK ? "Dev: AI reader connected (\(AIWordReader.ollamaModel))"
                                        : "Dev: AI reader offline — using on-device reading only"
                    }
            }
            #endif

            Spacer()

            Button { showCamera = true } label: {
                sourceRow("Take a photo", icon: "camera")
            }
            .buttonStyle(.plain)
            .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
            .opacity(UIImagePickerController.isSourceTypeAvailable(.camera) ? 1 : 0.4)

            // .current = the original file, so its GPS location isn't lost in a conversion
            PhotosPicker(selection: $pickerItem, matching: .images, preferredItemEncoding: .current) {
                sourceRow("Choose from Photos", icon: "photo.on.rectangle")
            }
            .buttonStyle(.plain)

            if let sample = UIImage(named: Self.samplePhotoName) {
                Button("Try the sample photo") { load(sample, locate: false) }
                    .buttonStyle(.mistText)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 20)
        .safeAreaInset(edge: .bottom) { MistTabBar() }
    }

    private func sourceRow(_ title: String, icon: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(Mist.ink)
                .frame(width: 48, height: 48)
                .background(Color.white.opacity(0.7), in: Circle())
            Text(title)
                .font(.serif(24))
                .foregroundStyle(Mist.ink)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Mist.muted)
        }
        .padding(18)
        .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 24))
    }

    // MARK: - 2. Split words

    private func workView(_ photo: UIImage) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                photoCard(photo)

                if !isReading && words.isEmpty {
                    Text("No words found in this photo. Try another one.")
                        .font(.system(size: 15))
                        .foregroundStyle(Mist.muted)
                }

                if !words.isEmpty {
                    PageHeader(title: "Words", detail: "\(doneIDs.count) of \(words.count) split", size: 30)
                    VStack(spacing: 8) {
                        ForEach(sortedWords) { wordRow($0) }
                    }
                    Text("Tap a word to cut it into letters. Tap × or long-press to skip words you don't need.")
                        .font(.system(size: 13))
                        .foregroundStyle(Mist.muted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom) { workBottomBar }
    }

    private func photoCard(_ photo: UIImage) -> some View {
        ZStack(alignment: .topTrailing) {
            if let cg = cgPhoto {
                WordPhotoView(photo: photo,
                              pixelSize: CGSize(width: cg.width, height: cg.height),
                              words: words, doneIDs: doneIDs) { open($0) }
                    .frame(maxWidth: .infinity, maxHeight: 300)
            }
            GlassIconButton(systemImage: "arrow.up.left.and.arrow.down.right", size: 36, label: "Full screen") {
                showFullPhoto = true
            }
            .padding(10)
        }
        .frame(maxWidth: .infinity)
        .background(Mist.ink.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 6) {
                if isReading {
                    ProgressView().controlSize(.mini)
                    Text("Reading…")
                } else {
                    Image(systemName: photoLocation == nil ? "mappin.slash" : "mappin.and.ellipse")
                    Text(photoPlace ?? (photoLocation == nil ? "No location" : "Finding address…"))
                        .lineLimit(1)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Mist.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .glass(Capsule())
            .padding(10)
        }
    }

    private func wordRow(_ word: WordBox) -> some View {
        let done = doneIDs.contains(word.id)
        let reading = pendingAI.contains(word.id)
        return HStack(spacing: 10) {
          Button { open(word) } label: {
            HStack(spacing: 14) {
                if let img = wordImages[word.id] {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 130, maxHeight: 44, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if reading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(word.text)
                            .font(.serif(20))
                            .foregroundStyle(Mist.ink)
                    }
                    Text(reading ? "Reading…" : (done ? "Done" : "Tap to split"))
                        .font(.system(size: 12))
                        .foregroundStyle(Mist.muted)
                }
                Image(systemName: done ? "checkmark.circle.fill" : "chevron.right")
                    .font(.system(size: done ? 20 : 14, weight: .semibold))
                    .foregroundStyle(done ? Mist.ink : Mist.muted)
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)

          // skip a word you don't need (Undo appears at the bottom)
          Button { remove(word) } label: {
              Image(systemName: "xmark")
                  .font(.system(size: 11, weight: .bold))
                  .foregroundStyle(Mist.muted)
                  .frame(width: 28, height: 28)
                  .background(Mist.ink.opacity(0.06), in: Circle())
                  .frame(width: 44, height: 44)   // easy to hit
                  .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Remove \(word.text)")
        }
        .padding(.vertical, 4)
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .background(Mist.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .opacity(done ? 0.6 : 1)
        .contextMenu {   // long-press works too
            Button("Remove", systemImage: "trash", role: .destructive) { remove(word) }
        }
    }

    /// One main button. It changes with progress; an Undo pill appears above it after a remove.
    private var workBottomBar: some View {
        VStack(spacing: 10) {
            if let removed = lastRemoved {
                Button { undoRemove() } label: {
                    HStack(spacing: 6) {
                        Text("Removed “\(removed.word.text)”").foregroundStyle(Mist.muted)
                        Text("Undo").fontWeight(.semibold).foregroundStyle(Mist.ink)
                    }
                    .font(.system(size: 14))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glass(Capsule())
                }
                .buttonStyle(.plain)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if !isReading {
                if words.isEmpty {
                    Button("Try another photo") { startOver() }
                        .buttonStyle(.mist)
                } else if allDone || !savedIDs.isEmpty {
                    Button(allDone ? "See my letters" : "Done with this photo") { path.append(.summary) }
                        .buttonStyle(.mist)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .animation(.snappy, value: lastRemoved?.word.id)
    }

    // MARK: - 3. Summary

    private var savedGlyphs: [Glyph] {
        savedIDs.compactMap { modelContext.model(for: $0) as? Glyph }
    }

    private var summaryView: some View {
        let letters = savedGlyphs
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(letters.isEmpty ? "No letters saved"
                                     : "\(letters.count) letter\(letters.count == 1 ? "" : "s") found")
                    .font(.serif(40))
                    .foregroundStyle(Mist.ink)
                Text(letters.isEmpty ? "Go back to split a word, or try another photo."
                                     : "They're on your Shelf now. Turn them into vectors next, or do it later.")
                    .font(.system(size: 15))
                    .foregroundStyle(Mist.muted)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 12) {
                    ForEach(letters) { g in
                        GlyphCard(glyph: g, showVector: false, caption: g.character)
                    }
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background { MistBackground(photo: backdrop) }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                if !letters.isEmpty {
                    NavigationLink(value: CollectStep.vectors(savedIDs)) {
                        Label("Make vectors", systemImage: "scribble.variable")
                    }
                    .buttonStyle(.mist)
                }
                HStack {
                    Button("Collect another photo") { startOver() }
                    Spacer()
                    Button(letters.isEmpty ? "Close" : "Finish") { finish() }
                }
                .buttonStyle(.mistText)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    // MARK: - Leaving

    /// Back to the Shelf, with this session's letters outlined. Collect is ready for the next photo.
    private func finish() {
        let ids = savedIDs
        startOver()
        savedIDs = []
        router.finishCollecting(ids)
    }

    /// Leave this photo: nothing saved → back to the start, something saved → Shelf.
    private func close() {
        if savedIDs.isEmpty { startOver() } else { finish() }
    }

    /// Same flow, next photo (letters already saved stay saved).
    private func startOver() {
        path = []
        photo = nil
        cgPhoto = nil
        backdrop = nil
        words = []
        wordImages = [:]
        doneIDs = []
        lastRemoved = nil
        sourcePhoto = nil
        pendingAI = []
        loadID = UUID()
        // savedIDs is kept on purpose: Finish outlines everything collected in this session
    }

    // MARK: - Words

    private func open(_ word: WordBox) {
        guard !pendingAI.contains(word.id),
              let cg = cgPhoto, let crop = cg.cropping(to: word.pixelRect) else { return }
        selectedWord = SelectedWord(wordID: word.id, image: crop, text: word.text, rect: word.pixelRect)
    }

    private func remove(_ word: WordBox) {
        guard let index = words.firstIndex(where: { $0.id == word.id }) else { return }
        withAnimation {
            lastRemoved = (word, index, doneIDs.contains(word.id))
            words.remove(at: index)
            doneIDs.remove(word.id)
        }
        let removedID = word.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            if lastRemoved?.word.id == removedID { withAnimation { lastRemoved = nil } }
        }
    }

    private func undoRemove() {
        guard let removed = lastRemoved else { return }
        withAnimation {
            words.insert(removed.word, at: min(removed.index, words.count))
            if removed.wasDone { doneIDs.insert(removed.word.id) }
            lastRemoved = nil
        }
    }

    // MARK: - Saving

    /// Save letters with the original photo and their place on it, and mark the word as done.
    private func saveLetters(_ letters: [CollectedLetter], from word: SelectedWord) {
        guard let cg = cgPhoto else { return }
        let source = sourcePhoto ?? makeSourcePhoto()
        let pw = CGFloat(cg.width), ph = CGFloat(cg.height)
        var made: [Glyph] = []
        for letter in letters {
            let glyph = Glyph(character: letter.character, imageData: letter.pngData, sourceWord: word.text,
                              latitude: photoLocation?.coordinate.latitude,
                              longitude: photoLocation?.coordinate.longitude,
                              placeName: photoPlace)
            modelContext.insert(glyph)
            glyph.photo = source
            let r = word.rect
            glyph.box = CGRect(x: (r.minX + letter.x0 * r.width) / pw,
                               y: r.minY / ph,
                               width: (letter.x1 - letter.x0) * r.width / pw,
                               height: r.height / ph)
            made.append(glyph)
        }
        try? modelContext.save()   // after saving, the IDs are permanent
        savedIDs.append(contentsOf: made.map(\.persistentModelID))
        doneIDs.insert(word.wordID)

        // EXPERIMENT (AIWordReader.swift): describe the lettering in the background
        // ("hand-painted serif · bagel shop"). Offline, nothing happens and nothing waits.
        let wordImage = word.image
        let context = modelContext
        Task {
            guard let style = await AIWordReader.describe(word: wordImage, photo: cg) else { return }
            for g in made where g.modelContext != nil && !g.isDeleted {
                g.styleTag = style.style
                g.makeTag = style.make
                g.shopType = style.shop
            }
            try? context.save()
        }

        // last word done: go straight to the summary
        if allDone {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                if allDone && path.isEmpty { path.append(.summary) }
            }
        }
    }

    private func makeSourcePhoto() -> SourcePhoto {
        let data = photo.flatMap { PhotoTools.storageData(for: $0) } ?? Data()
        let s = SourcePhoto(imageData: data,
                            latitude: photoLocation?.coordinate.latitude,
                            longitude: photoLocation?.coordinate.longitude,
                            placeName: photoPlace)
        modelContext.insert(s)
        sourcePhoto = s
        return s
    }

    // MARK: - Loading a photo

    /// - data: the original photo file, used to read its GPS (Photos picks).
    /// - locate: fall back to the phone's current location (off for the sample photo).
    private func load(_ image: UIImage, data: Data? = nil, locate: Bool = true) {
        let up = WordSplitter.upright(image)
        photo = up
        cgPhoto = up.cgImage
        words = []
        wordImages = [:]
        doneIDs = []
        lastRemoved = nil
        sourcePhoto = nil
        pendingAI = []
        backdrop = up.preparingThumbnail(of: CGSize(width: 200, height: 200 * up.size.height / max(up.size.width, 1)))
        findLocation(data: data, locate: locate)
        guard let cg = up.cgImage else { return }
        isReading = true
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                WordSplitter.readWords(cg)
            }.value
            var crops: [UUID: UIImage] = [:]
            for w in found {
                if let c = cg.cropping(to: w.pixelRect) { crops[w.id] = UIImage(cgImage: c) }
            }
            words = found
            wordImages = crops
            await readWordsWithAI(found, in: cg)   // EXPERIMENT (AIWordReader.swift)
            isReading = false
        }
    }

    /// EXPERIMENT: right after Vision finds the words, an AI re-reads every word crop in the
    /// background (no AI label anywhere). The photo keeps saying "Reading…" until all answers are in,
    /// or at most 10 s; words still being read after that show a small spinner in the list.
    private func readWordsWithAI(_ found: [WordBox], in cg: CGImage) async {
        guard AIWordReader.isEnabled, !found.isEmpty, await AIWordReader.isReachable() else { return }
        let id = loadID
        pendingAI = Set(found.map(\.id))
        for w in found {
            guard let crop = cg.cropping(to: w.pixelRect) else { pendingAI.remove(w.id); continue }
            Task {
                let better = await AIWordReader.read(crop, ocrGuess: w.text, timeout: 30)
                guard loadID == id else { return }
                if let better, let i = words.firstIndex(where: { $0.id == w.id }) {
                    words[i].text = better
                }
                pendingAI.remove(w.id)
            }
        }
        let deadline = Date().addingTimeInterval(10)
        while !pendingAI.isEmpty, Date() < deadline, loadID == id {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// Photo's own GPS first, else the phone's location; then look up a readable address.
    private func findLocation(data: Data?, locate: Bool) {
        let id = UUID()
        loadID = id
        photoLocation = nil
        photoPlace = nil
        Task {
            var loc = data.flatMap { LocationHelper.gpsLocation(from: $0) }
            if loc == nil && locate {
                loc = await LocationHelper.shared.currentLocation()
            }
            guard loadID == id, let loc else { return }
            photoLocation = loc
            sourcePhoto?.latitude = loc.coordinate.latitude
            sourcePhoto?.longitude = loc.coordinate.longitude
            let place = await LocationHelper.placeName(for: loc)
            if loadID == id {
                photoPlace = place
                sourcePhoto?.placeName = place
            }
        }
    }
}

// MARK: - Photo with tappable word boxes

/// The photo with word boxes. One tap layer handles all taps, so overlapping boxes
/// don't block each other; several words under the finger -> "Which word?" menu.
struct WordPhotoView: View {
    let photo: UIImage
    let pixelSize: CGSize
    let words: [WordBox]
    let doneIDs: Set<UUID>
    var zoom: CGFloat = 1
    var onPick: (WordBox) -> Void

    @State private var choices: [WordBox] = []
    @State private var showChoices = false

    var body: some View {
        Image(uiImage: photo)
            .resizable()
            .scaledToFit()
            .overlay {
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        ForEach(words) { word in
                            let r = viewRect(word.pixelRect, geo.size)
                            let done = doneIDs.contains(word.id)
                            RoundedRectangle(cornerRadius: 3 / zoom)
                                .fill(done ? Mist.ink.opacity(0.35) : Color.white.opacity(0.15))
                                .overlay(RoundedRectangle(cornerRadius: 3 / zoom)
                                    .stroke(Color.white, lineWidth: (done ? 1 : 2) / zoom))   // thin at any zoom
                                .shadow(color: .black.opacity(0.4), radius: 2 / zoom)
                                .frame(width: r.width, height: r.height)
                                .offset(x: r.minX, y: r.minY)
                        }
                        .allowsHitTesting(false)

                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(coordinateSpace: .local) { location in
                                handleTap(location, geo.size)
                            }
                    }
                }
            }
            .confirmationDialog("Which word?", isPresented: $showChoices, titleVisibility: .visible) {
                ForEach(choices) { word in
                    Button(word.text) { onPick(word) }
                }
            }
    }

    private func viewRect(_ r: CGRect, _ size: CGSize) -> CGRect {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return .zero }
        let sx = size.width / pixelSize.width, sy = size.height / pixelSize.height
        return CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy)
    }

    private func handleTap(_ location: CGPoint, _ size: CGSize) {
        guard size.width > 0, pixelSize.width > 0 else { return }
        let sx = size.width / pixelSize.width, sy = size.height / pixelSize.height
        let p = CGPoint(x: location.x / sx, y: location.y / sy)
        let tolerance = 10 / (sx * zoom)   // ~10 screen points at any zoom

        let hits = words
            .filter { $0.pixelRect.insetBy(dx: -tolerance, dy: -tolerance).contains(p) }
            .sorted { $0.pixelRect.width * $0.pixelRect.height < $1.pixelRect.width * $1.pixelRect.height }

        if hits.count == 1 {
            onPick(hits[0])
        } else if hits.count > 1 {
            choices = hits
            showChoices = true
        }
    }
}

// MARK: - Full-screen zoom viewer

/// Full screen, so pinching and dragging never fight with page scrolling.
struct ZoomPhotoViewer: View {
    let photo: UIImage
    let pixelSize: CGSize
    let words: [WordBox]
    let doneIDs: Set<UUID>
    var onPick: (WordBox) -> Void

    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var lastPan: CGSize = .zero
    @State private var imageSize: CGSize = .zero
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()

            WordPhotoView(photo: photo, pixelSize: pixelSize, words: words,
                          doneIDs: doneIDs, zoom: zoom, onPick: onPick)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { imageSize = $0 }
                .scaleEffect(zoom)
                .offset(pan)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            zoom = min(max(lastZoom * value.magnification, 1), 6)
                            pan = clampedPan(pan)
                        }
                        .onEnded { _ in
                            if zoom < 1.05 {
                                resetZoom()
                            } else {
                                lastZoom = zoom
                                pan = clampedPan(pan)
                                lastPan = pan
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 10)
                        .onChanged { value in
                            pan = clampedPan(CGSize(width: lastPan.width + value.translation.width,
                                                    height: lastPan.height + value.translation.height))
                        }
                        .onEnded { _ in lastPan = pan }
                )

            GlassIconButton(systemImage: "xmark", size: 40, label: "Close") { dismiss() }
                .padding(.leading, 16)
                .padding(.top, 8)
        }
    }

    /// Don't let the photo be dragged past its edges.
    private func clampedPan(_ p: CGSize) -> CGSize {
        let maxX = max(0, (zoom - 1) * imageSize.width / 2)
        let maxY = max(0, (zoom - 1) * imageSize.height / 2)
        return CGSize(width: min(max(p.width, -maxX), maxX),
                      height: min(max(p.height, -maxY), maxY))
    }

    private func resetZoom() {
        zoom = 1
        lastZoom = 1
        pan = .zero
        lastPan = .zero
    }
}

// MARK: - Split sheet

/// The word with draggable cut lines and a preview of each letter.
struct WordSplitSheet: View {
    let word: SelectedWord
    var onSave: ([CollectedLetter]) -> Void

    @State private var text: String
    @State private var cuts: [CGFloat] = []
    @State private var skipped: Set<Int> = []
    @Environment(\.dismiss) private var dismiss

    init(word: SelectedWord, onSave: @escaping ([CollectedLetter]) -> Void) {
        self.word = word
        self.onSave = onSave
        _text = State(initialValue: word.text)
    }

    private var chars: [Character] { Array(text.filter { !$0.isWhitespace }) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    TextField("Word", text: $text)
                        .font(.serif(34))
                        .foregroundStyle(Mist.ink)
                        .multilineTextAlignment(.center)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.vertical, 8)
                        .background(Mist.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    Text("Fix the word if it was misread, then drag the handles to line up the cuts.")
                        .font(.system(size: 13))
                        .foregroundStyle(Mist.muted)
                        .multilineTextAlignment(.center)

                    Image(uiImage: UIImage(cgImage: word.image))
                        .resizable()
                        .scaledToFit()
                        .overlay { dividerLayer }
                        .frame(maxHeight: 200)
                        .padding(.bottom, 32)   // room for the drag handles

                    letterPreviews

                    Text("Tap a letter to skip it.")
                        .font(.system(size: 13))
                        .foregroundStyle(Mist.muted)

                    // start over, well below the handles so they aren't hit by accident
                    HStack(spacing: 4) {
                        Text("Start over:").font(.system(size: 13)).foregroundStyle(Mist.muted)
                        Button("Auto") { autoCuts() }
                        Button("Even") {
                            cuts = WordSplitter.evenCuts(chars.count)
                            skipped = []
                        }
                    }
                    .buttonStyle(.mistText)
                    .padding(.top, 24)
                }
                .padding()
            }
            .background { MistBackground() }
            .navigationTitle("Cut into letters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(cuts.count != max(chars.count - 1, 0) || chars.isEmpty)
                }
            }
            .onChange(of: text) { _, _ in autoCuts() }
            .onAppear { autoCuts() }
        }
        .tint(Mist.ink)
    }

    private var letterPreviews: some View {
        let slices = WordSplitter.slice(word.image, cuts: cuts)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 56))], spacing: 8) {
            ForEach(Array(chars.enumerated()), id: \.offset) { i, ch in
                VStack(spacing: 4) {
                    if i < slices.count, let s = slices[i] {
                        Image(uiImage: UIImage(cgImage: s))
                            .resizable()
                            .scaledToFit()
                            .frame(height: 56)
                    } else {
                        Mist.ink.opacity(0.08).frame(width: 30, height: 56)
                    }
                    Text(String(ch))
                        .font(.serif(15))
                        .foregroundStyle(Mist.ink)
                }
                .padding(6)
                .background(Mist.tile, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(skipped.contains(i) ? 0.25 : 1)
                .onTapGesture {
                    if skipped.contains(i) { skipped.remove(i) } else { skipped.insert(i) }
                }
            }
        }
    }

    /// Cut lines with round handles below the image.
    private var dividerLayer: some View {
        GeometryReader { geo in
            ForEach(cuts.indices, id: \.self) { i in
                ZStack {
                    Color.clear.frame(width: 30)   // wider touch target
                    Rectangle().fill(Color.yellow).frame(width: 2)
                        .shadow(color: .black.opacity(0.4), radius: 1)
                }
                .frame(height: geo.size.height)
                .overlay(alignment: .bottom) {
                    Circle()
                        .fill(Mist.ink)
                        .overlay(Circle().stroke(Color.yellow, lineWidth: 2))
                        .frame(width: 22, height: 22)
                        .offset(y: 26)
                }
                .contentShape(Rectangle())
                .position(x: cuts[i] * geo.size.width, y: geo.size.height / 2)
                .gesture(
                    DragGesture(coordinateSpace: .named("word"))
                        .onChanged { value in
                            guard i < cuts.count, geo.size.width > 0 else { return }
                            let x = value.location.x / geo.size.width
                            let lo = (i == 0 ? 0 : cuts[i - 1]) + 0.02
                            let hi = (i == cuts.count - 1 ? 1 : cuts[i + 1]) - 0.02
                            cuts[i] = min(max(x, lo), hi)
                        }
                )
            }
        }
        .coordinateSpace(.named("word"))
    }

    private func autoCuts() {
        cuts = WordSplitter.suggestCuts(word.image, count: chars.count)
        skipped = []
    }

    private func save() {
        let slices = WordSplitter.slice(word.image, cuts: cuts)
        let edges: [CGFloat] = [0] + cuts + [1]
        var out: [CollectedLetter] = []
        for (i, ch) in chars.enumerated() where !skipped.contains(i) && (ch.isLetter || ch.isNumber) {
            guard i < slices.count, let s = slices[i], let png = UIImage(cgImage: s).pngData() else { continue }
            out.append(CollectedLetter(character: String(ch), pngData: png,
                                       x0: edges[i], x1: edges[min(i + 1, edges.count - 1)]))
        }
        onSave(out)
        dismiss()
    }
}

#Preview {
    CollectFlowView()
        .environment(AppRouter())
        .modelContainer(for: [Glyph.self, SourcePhoto.self], inMemory: true)
}
