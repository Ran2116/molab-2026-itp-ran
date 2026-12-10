import SwiftUI
import PhotosUI
import SwiftData
import CoreLocation

/// A word the user tapped, ready to cut.
struct SelectedWord: Identifiable {
    let id = UUID()
    let wordID: UUID
    let image: CGImage      // the word, straightened if Vision saw it tilted
    let text: String
    let quad: Quad          // the word's area on the photo (pixels)
    let vertical: Bool      // first guess: letters stacked top to bottom
}

/// Steps pushed inside the collect flow.
enum CollectStep: Hashable {
    case summary
    case vectors([PersistentIdentifier])
}

/// The Collect tab (the app opens here):
/// 1. Take or choose a photo → Vision (accurate) finds the words, on any number of lines.
/// 2. Tap a word (on the photo or in the list) → check the cut → save its letters.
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
    @State private var savedIDs: [PersistentIdentifier] = []   // letters saved in this session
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
    @Environment(AppRouter.self) private var router

    /// Name of the test image in Assets.xcassets.
    static let samplePhotoName = "SamplePhoto"

    private var allDone: Bool { !words.isEmpty && words.allSatisfy { doneIDs.contains($0.id) } }

    /// Words not cut yet first, finished ones at the bottom.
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
            // camera with the photo library in the corner, like Apple's Camera
            CaptureView(onPhoto: { img in load(img) },
                        onLibraryItem: { item in pickerItem = item })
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
            WordSplitSheet(word: word) { letters, vertical in saveLetters(letters, from: word, vertical: vertical) }
        }
        .sensoryFeedback(.success, trigger: allDone) { _, new in new }
    }

    // MARK: - 1. Pick a photo

    private var startView: some View {
        VStack(spacing: 0) {
            #if DEBUG
            // only in builds run from Xcode: is the AI reader reachable? (users never see this)
            if AIWordReader.isEnabled {
                Label(aiStatus ?? "Dev: checking AI reader…",
                      systemImage: aiStatus == nil ? "ellipsis" : (aiOK ? "checkmark.circle" : "bolt.slash"))
                    .font(.system(size: 12))
                    .foregroundStyle(Mist.muted)
                    .padding(.top, 8)
                    .task {
                        aiOK = await AIWordReader.isReachable(force: true)
                        aiStatus = aiOK ? "Dev: AI reader connected (\(AIWordReader.ollamaModel))"
                                        : "Dev: AI reader offline — using on-device reading only"
                    }
            }
            #endif

            Spacer()

            // the one thing on this page (like Shazam): a big glowing button that opens the camera
            VStack(spacing: 34) {
                Text("Tap to collect")
                    .font(.serif(30))
                    .foregroundStyle(Mist.ink)
                Button { showCamera = true } label: {
                    GlowButton()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Collect letters")
            }
            .offset(y: -30)

            Spacer()

            #if DEBUG
            if let sample = UIImage(named: Self.samplePhotoName) {
                Button("Try the sample photo") { load(sample, locate: false) }
                    .buttonStyle(.mistText)
                    .padding(.bottom, 24)
            }
            #endif
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .safeAreaInset(edge: .bottom) { MistTabBar() }
    }

    // MARK: - 2. Pick words

    private func workView(_ photo: UIImage) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                photoCard(photo)

                if !isReading && words.isEmpty {
                    Text("No words found in this photo.")
                        .font(.system(size: 15))
                        .foregroundStyle(Mist.muted)
                }

                if !words.isEmpty {
                    PageHeader(title: "Words", detail: "\(doneIDs.count) of \(words.count) cut", size: 30)
                    VStack(spacing: 8) {
                        ForEach(sortedWords) { wordRow($0) }
                    }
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
                        Text(reading ? "Reading…" : (done ? "Done" : "Tap to cut"))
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
                    .frame(width: 44, height: 44)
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
                    Button(allDone ? "See my letters" : "Done · \(savedIDs.count) letter\(savedIDs.count == 1 ? "" : "s") saved") {
                        path.append(.summary)
                    }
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
            VStack(spacing: 30) {
                VStack(spacing: 6) {
                    Text(letters.isEmpty ? "No letters saved"
                                         : "\(letters.count) letter\(letters.count == 1 ? "" : "s") found")
                        .font(.serif(40))
                        .foregroundStyle(Mist.ink)
                    if let source = summarySource(letters) {
                        Text(source)
                            .font(.system(size: 14))
                            .foregroundStyle(Mist.muted)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)

                if !letters.isEmpty {
                    // loose scraps, as if just cut out: each leans and sits a little off the grid
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 26) {
                        ForEach(Array(letters.enumerated()), id: \.element.id) { i, g in
                            let key = g.character + "\(i)"
                            Color.clear
                                .aspectRatio(0.8, contentMode: .fit)
                                .overlay { GlyphArt(glyph: g, fill: true) }
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .padding(5)
                                .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .shadow(color: Color(red: 40 / 255, green: 30 / 255, blue: 20 / 255).opacity(0.16), radius: 8, y: 6)
                                .rotationEffect(.degrees(Self.lean(key, max: 9)))
                                .offset(x: Self.lean(key + "x", max: 8), y: Self.lean(key + "y", max: 12))
                                .padding(.horizontal, 8)
                        }
                    }
                    .padding(.horizontal, 12)

                    Label("Saved to your Shelf", systemImage: "checkmark")
                        .font(.system(size: 13))
                        .foregroundStyle(Mist.muted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background { MistBackground(photo: backdrop) }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 14) {
                if !letters.isEmpty {
                    NavigationLink(value: CollectStep.vectors(savedIDs)) {
                        Label("Make vectors", systemImage: "scribble.variable")
                    }
                    .buttonStyle(.mist)
                }
                Button("Collect another") { startOver() }
                    .buttonStyle(.mistText)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 24)
        }
    }

    /// "From “LICENSED” · Atlantic Ave" under the title.
    private func summarySource(_ letters: [Glyph]) -> String? {
        let words = letters.compactMap(\.sourceWord).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        var parts: [String] = []
        if let first = words.first {
            parts.append(words.count == 1 ? "From “\(first)”" : "From \(words.count) words")
        }
        if let place = letters.compactMap(\.placeName).first {
            parts.append(place.components(separatedBy: ",").first ?? place)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// A small, steady tilt or nudge per item (the same letter always sits the same way).
    private static func lean(_ key: String, max: Double) -> Double {
        let h = key.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return (Double(h % 1000) / 1000 * 2 - 1) * max
    }

    // MARK: - Leaving

    /// Back to the Shelf, with this session's letters outlined. Collect is ready for the next photo.
    private func finish() {
        let ids = savedIDs
        startOver()
        savedIDs = []
        router.finishCollecting(ids)
    }

    /// Done, straight to Make (newest letters come first in its strip).
    private func finishToMake() {
        startOver()
        savedIDs = []
        router.tab = .make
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

    /// Open the cut sheet for a word. Tilted words are straightened first, using the four
    /// corners Vision found, so the cuts can stay straight.
    private func open(_ word: WordBox) {
        guard !pendingAI.contains(word.id), let cg = cgPhoto else { return }
        let quad = word.quad ?? Quad(rect: word.pixelRect)
        let image = WordSplitter.straighten(cg, quad: quad) ?? cg.cropping(to: word.pixelRect)
        guard let image else { return }
        // a word much taller than wide is probably letters stacked top to bottom
        let vertical = image.height * 10 > image.width * 13 && word.text.count > 1
        selectedWord = SelectedWord(wordID: word.id, image: image, text: word.text, quad: quad, vertical: vertical)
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
    /// x0/x1 are positions along the word: across its width, or down its height when vertical.
    private func saveLetters(_ letters: [CollectedLetter], from word: SelectedWord, vertical: Bool) {
        guard let cg = cgPhoto, !letters.isEmpty else { return }
        let source = sourcePhoto ?? makeSourcePhoto()
        let pw = CGFloat(cg.width), ph = CGFloat(cg.height)
        let readWord = word.text.filter { !$0.isWhitespace }
        var made: [Glyph] = []
        // colours worked out across the whole word, so the background is clear
        let inks = WordSplitter.inkColors(word.image, spans: letters.map { ($0.x0, $0.x1) }, vertical: vertical)
        for (n, letter) in letters.enumerated() {
            let glyph = Glyph(character: letter.character, imageData: letter.pngData,
                              sourceWord: readWord.isEmpty ? nil : readWord,
                              latitude: photoLocation?.coordinate.latitude,
                              longitude: photoLocation?.coordinate.longitude,
                              placeName: photoPlace)
            modelContext.insert(glyph)
            glyph.photo = source
            if let c = (n < inks.count ? inks[n] : nil)
                ?? UIImage(data: letter.pngData)?.cgImage.flatMap({ WordSplitter.inkColor($0) }) {
                glyph.inkColorHex = LetterColors.hex(r: c.r, g: c.g, b: c.b)
                glyph.colorName = LetterColors.name(r: c.r, g: c.g, b: c.b)
            }
            // the letter's corners on the photo, then the box around them (0–1)
            let uv: [(CGFloat, CGFloat)] = vertical
                ? [(0, letter.x0), (1, letter.x0), (1, letter.x1), (0, letter.x1)]
                : [(letter.x0, 0), (letter.x1, 0), (letter.x1, 1), (letter.x0, 1)]
            let corners = uv.map { word.quad.point(u: $0.0, v: $0.1) }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            glyph.box = CGRect(x: xs.min()! / pw, y: ys.min()! / ph,
                               width: (xs.max()! - xs.min()!) / pw, height: (ys.max()! - ys.min()!) / ph)
            made.append(glyph)
        }
        try? modelContext.save()   // after saving, the IDs are permanent
        savedIDs.append(contentsOf: made.map(\.persistentModelID))
        doneIDs.insert(word.wordID)

        // EXPERIMENT (AIWordReader.swift): describe the lettering in the background
        // ("hand-painted serif · bagel shop"). Offline, nothing happens and nothing waits.
        let strip = word.image
        let context = modelContext
        Task {
            guard let style = await AIWordReader.describe(word: strip, photo: cg) else { return }
            for g in made where g.modelContext != nil && !g.isDeleted {
                g.styleChecked = true
                g.styleTag = style.style
                g.makeTag = style.make
                g.shopType = style.shop
                // the AI sees past shadows and coloured light; the user's vector colour still wins
                if g.vector == nil, let c = style.color { g.colorName = c }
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
    /// or at most 10 s. Offline (or Ollama not running), this is skipped right away.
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
                    let k = pixelSize.width > 0 ? geo.size.width / pixelSize.width : 0
                    ZStack(alignment: .topLeading) {
                        ForEach(words) { word in
                            let done = doneIDs.contains(word.id)
                            let q = word.quad ?? Quad(rect: word.pixelRect)
                            let path = Path { p in
                                p.addLines(q.points.map { CGPoint(x: $0.x * k, y: $0.y * k) })
                                p.closeSubpath()
                            }
                            path
                                .fill(done ? Mist.ink.opacity(0.35) : Color.white.opacity(0.15))
                                .overlay(path.stroke(Color.white, lineWidth: (done ? 1 : 2) / zoom))   // thin at any zoom
                                .shadow(color: .black.opacity(0.4), radius: 2 / zoom)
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

// MARK: - Check the cut

/// The word (straightened if it was tilted), already cut. Across: cuts are vertical lines. Down (letters stacked):
/// cuts are horizontal lines. Drag a handle only if a cut is wrong; tap a letter to skip it.
struct WordSplitSheet: View {
    let word: SelectedWord
    var onSave: ([CollectedLetter], Bool) -> Void

    @State private var text: String
    @State private var vertical: Bool
    @State private var cuts: [CGFloat] = []      // 0–1 along the strip (width, or height when vertical)
    @State private var skipped: Set<Int> = []
    @State private var labels: [Int: String] = [:]   // letters typed for single pieces
    @State private var renaming: Int?
    @State private var newLabel = ""
    @State private var sideways: CGImage?        // the strip turned left, so stacked letters run across
    @Environment(\.dismiss) private var dismiss

    init(word: SelectedWord, onSave: @escaping ([CollectedLetter], Bool) -> Void) {
        self.word = word
        self.onSave = onSave
        _text = State(initialValue: word.text)
        _vertical = State(initialValue: word.vertical)
    }

    private var chars: [Character] { Array(text.filter { !$0.isWhitespace }) }

    /// The image the cut lines measure along the x axis.
    private var cutImage: CGImage { vertical ? (sideways ?? word.image) : word.image }

    /// One upright image per letter.
    private var slices: [CGImage?] {
        let raw = WordSplitter.slice(cutImage, cuts: cuts)
        return vertical ? raw.map { $0.flatMap { WordSplitter.rotated($0, clockwise: true) } } : raw
    }

    /// Pieces between the cuts. Can differ from the word's letters while the user adds or removes cuts.
    private var pieceCount: Int { cuts.count + 1 }

    /// The letter for piece i: typed for that piece, else the word's letter, else "?".
    private func label(_ i: Int) -> String {
        if let typed = labels[i] { return typed }
        return i < chars.count ? String(chars[i]) : "?"
    }

    private func isSaveable(_ i: Int) -> Bool {
        guard !skipped.contains(i), let c = label(i).first else { return false }
        return c.isLetter || c.isNumber
    }

    private var keptCount: Int { (0..<pieceCount).filter(isSaveable).count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HStack(spacing: 10) {
                        Text("Reads").font(.system(size: 13)).foregroundStyle(Mist.muted)
                        TextField("Word", text: $text)
                            .font(.serif(28))
                            .foregroundStyle(Mist.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Image(systemName: "pencil").font(.system(size: 13)).foregroundStyle(Mist.muted)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 52)
                    .background(Mist.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    HStack {
                        Text("Letters run")
                            .font(.system(size: 13))
                            .foregroundStyle(Mist.muted)
                        Spacer()
                        MistSegmented(selection: $vertical, options: [false, true]) { $0 ? "Down" : "Across" }
                    }

                    stripView

                    if pieceCount != chars.count {
                        Text("\(pieceCount) pieces, but “\(text)” has \(chars.count) letters.")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Mist.ink)
                            .multilineTextAlignment(.center)
                            .padding(10)
                            .frame(maxWidth: .infinity)
                            .background(Color.white.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                    }

                    letterPreviews


                    HStack(spacing: 4) {
                        Text("Start over:").font(.system(size: 13)).foregroundStyle(Mist.muted)
                        Button("Auto") { autoCuts() }
                        Button("Even") {
                            cuts = WordSplitter.evenCuts(chars.count)
                            skipped = []
                        }
                    }
                    .buttonStyle(.mistText)
                    .padding(.top, 8)
                }
                .padding()
            }
            .background { MistBackground() }
            .navigationTitle("Check the cut")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(keptCount == 1 ? "Save 1 letter" : "Save \(keptCount) letters") { save() }
                    .buttonStyle(.mist)
                    .disabled(keptCount == 0)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            .onChange(of: text) { _, _ in autoCuts() }
            .onChange(of: vertical) { _, _ in autoCuts() }
            .alert("Which letter is this?", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Letter", text: $newLabel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save") {
                    if let i = renaming, let c = newLabel.trimmingCharacters(in: .whitespaces).first {
                        labels[i] = String(c)
                        skipped.remove(i)
                    }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
            .onAppear {
                sideways = WordSplitter.rotated(word.image, clockwise: false)
                autoCuts()
            }
        }
        .tint(Mist.ink)
    }

    /// The strip with its cut lines; handles sit below (across) or to the right (down).
    @ViewBuilder
    private var stripView: some View {
        let image = Image(uiImage: UIImage(cgImage: word.image)).resizable().scaledToFit()
        if vertical {
            image
                .overlay { cutLines(horizontal: true) }
                .frame(maxHeight: 340)
                .padding(.trailing, 32)
        } else {
            image
                .overlay { cutLines(horizontal: false) }
                .frame(maxHeight: 200)
                .padding(.bottom, 32)
        }
    }

    /// horizontal = lines run across (stacked letters), handles on the right.
    private func cutLines(horizontal: Bool) -> some View {
        GeometryReader { geo in
            let length = horizontal ? geo.size.height : geo.size.width
            // tap the strip to add a cut there
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { loc in
                    guard length > 0 else { return }
                    addCut(at: (horizontal ? loc.y : loc.x) / length)
                }
            ForEach(cuts.indices, id: \.self) { i in
                let at = i < cuts.count ? cuts[i] : 0   // a removed cut can still be drawn once
                ZStack {
                    if horizontal {
                        Color.clear.frame(height: 30)
                        Rectangle().fill(Color.white).frame(height: 2)
                    } else {
                        Color.clear.frame(width: 30)
                        Rectangle().fill(Color.white).frame(width: 2)
                    }
                }
                .shadow(color: .black.opacity(0.35), radius: 1.5)
                .frame(width: horizontal ? geo.size.width : nil, height: horizontal ? nil : geo.size.height)
                .overlay(alignment: horizontal ? .trailing : .bottom) {
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().fill(Mist.ink).frame(width: 7, height: 7))
                        .shadow(color: Color(red: 30 / 255, green: 25 / 255, blue: 20 / 255).opacity(0.25), radius: 4, y: 2)
                        .frame(width: 24, height: 24)
                        .offset(x: horizontal ? 26 : 0, y: horizontal ? 0 : 26)
                }
                .contentShape(Rectangle())
                .position(horizontal ? CGPoint(x: geo.size.width / 2, y: at * length)
                                     : CGPoint(x: at * length, y: geo.size.height / 2))
                .onTapGesture(count: 2) { removeCut(i) }
                .gesture(
                    DragGesture(coordinateSpace: .named("strip"))
                        .onChanged { value in
                            guard i < cuts.count, length > 0 else { return }
                            let t = (horizontal ? value.location.y : value.location.x) / length
                            let lo = (i == 0 ? 0 : cuts[i - 1]) + 0.02
                            let hi = (i == cuts.count - 1 ? 1 : cuts[i + 1]) - 0.02
                            cuts[i] = min(max(t, lo), hi)
                        }
                )
            }
        }
        .coordinateSpace(.named("strip"))
    }

    private var letterPreviews: some View {
        let s = slices
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 52))], spacing: 8) {
            ForEach(0..<pieceCount, id: \.self) { i in
              Menu {
                Button("Change letter", systemImage: "pencil") {
                    newLabel = label(i) == "?" ? "" : label(i)
                    renaming = i
                }
                Button(skipped.contains(i) ? "Keep" : "Skip", systemImage: skipped.contains(i) ? "arrow.uturn.backward" : "xmark") {
                    if skipped.contains(i) { skipped.remove(i) } else { skipped.insert(i) }
                }
              } label: {
                VStack(spacing: 4) {
                    if i < s.count, let img = s[i] {
                        Image(uiImage: UIImage(cgImage: img))
                            .resizable()
                            .scaledToFit()
                            .frame(height: 52)
                    } else {
                        Mist.ink.opacity(0.08).frame(width: 30, height: 52)
                    }
                    Text(label(i))
                        .font(.serif(15))
                        .foregroundStyle(label(i) == "?" ? Mist.muted : Mist.ink)
                }
                .padding(6)
                .background(Mist.tile, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(isSaveable(i) ? 1 : 0.3)
              }
              .buttonStyle(.plain)
            }
        }
    }

    /// New cut at t (0–1), kept in order and not right on top of another.
    private func addCut(at t: CGFloat) {
        guard t > 0.02, t < 0.98, !cuts.contains(where: { abs($0 - t) < 0.02 }) else { return }
        cuts.append(t)
        cuts.sort()
        labels = [:]   // pieces shifted, so typed letters no longer line up
    }

    private func removeCut(_ i: Int) {
        guard i < cuts.count else { return }
        cuts.remove(at: i)
        labels = [:]
    }

    private func autoCuts() {
        cuts = WordSplitter.suggestCuts(cutImage, count: chars.count)
        skipped = []
        labels = [:]
    }

    private func save() {
        let s = slices
        let edges: [CGFloat] = [0] + cuts + [1]
        var out: [CollectedLetter] = []
        for i in 0..<pieceCount where isSaveable(i) {
            guard i < s.count, let img = s[i], let png = UIImage(cgImage: img).pngData() else { continue }
            out.append(CollectedLetter(character: label(i), pngData: png,
                                       x0: edges[i], x1: edges[min(i + 1, edges.count - 1)]))
        }
        onSave(out, vertical)
        dismiss()
    }
}

#Preview {
    CollectFlowView()
        .environment(AppRouter())
        .modelContainer(for: [Glyph.self, SourcePhoto.self], inMemory: true)
}

// MARK: - Collect button

/// Big frosted button with a soft white glow that keeps breathing outwards.
private struct GlowButton: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            // steady glow
            Circle()
                .fill(RadialGradient(colors: [.white.opacity(0.95), .white.opacity(0.45), .white.opacity(0)],
                                     center: .center, startRadius: 60, endRadius: 170))
                .frame(width: 340, height: 340)
                .blur(radius: 14)
            // two rings of light that drift out and fade, one after the other
            ForEach(0..<2, id: \.self) { i in
                Circle()
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 200, height: 200)
                    .blur(radius: 10)
                    .scaleEffect(pulse ? 1.6 : 0.85)
                    .opacity(pulse ? 0 : 0.9)
                    .animation(.easeOut(duration: 2.6).repeatForever(autoreverses: false).delay(Double(i) * 1.3),
                               value: pulse)
            }
            // the button
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 66, weight: .light))
                .foregroundStyle(Mist.ink)
                .frame(width: 200, height: 200)
                .background(Color.white.opacity(0.7), in: Circle())
                .glass(Circle())
                .shadow(color: .white.opacity(0.9), radius: 20)
                .shadow(color: Color(red: 30 / 255, green: 25 / 255, blue: 20 / 255).opacity(0.10), radius: 20, y: 18)
        }
        .frame(width: 260, height: 260)
        .contentShape(Circle())
        .onAppear { pulse = true }
    }
}
